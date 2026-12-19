/*
 * vk_run.c
 *
 * This source file is part of the FoundationDB open source project
 *
 * Copyright 2013-2026 Apple Inc. and the FoundationDB project authors
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

/*
 * Runs one SPIR-V compute kernel printed from MicroC on one Vulkan device, chosen by UUID (or a name substring,
 * for llvmpipe), never by index: Vulkan and nvidia-smi number the cards differently.
 *
 *   vk_run <kernel.spv> <device> <groups> <iterations> <name:size:key> ...
 *
 * Buffers bind in the listed order, which is the kernel's order. key is the generator key, -1 for zero, or
 * @<file>+<byte offset> for the file's bytes from there. size counts 32-bit words. VK_RUN_PUSH=<n> passes n as a
 * 32-bit push constant; VK_RUN_DUMP=<dir> writes each buffer to <dir>/<name>.bin after the first dispatch.
 * Buffers live in device-local memory, filled from and read back to host staging buffers. Prints "<kernel> <buffer>
 * <fnv1a>" per buffer after one dispatch, then the dispatch time from GPU timestamps, without the copies; every
 * timed dispatch starts from the initial contents, so a kernel that changes its input times the same work.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

#include "common.h"

#define CHECK(call)                                                                                                    \
	do {                                                                                                               \
		VkResult result_ = (call);                                                                                     \
		if (result_ != VK_SUCCESS) {                                                                                   \
			fprintf(stderr, "%s failed: %d\n", #call, (int)result_);                                                   \
			exit(2);                                                                                                   \
		}                                                                                                              \
	} while (0)

typedef struct {
	char name[64];
	uint32_t size;
	int key;
	char path[256];
	long offset;
	VkBuffer buffer;
	VkDeviceMemory memory;
	VkBuffer upload;
	VkDeviceMemory uploadMemory;
	VkBuffer download;
	VkDeviceMemory downloadMemory;
	uint32_t* words;
} Buffer;

static void formatUuid(const uint8_t* uuid, char* out) {
	static const int groups[] = { 4, 2, 2, 2, 6 };
	char* cursor = out;
	int byte = 0;
	cursor += sprintf(cursor, "GPU");
	for (int group = 0; group < 5; group++) {
		*cursor++ = '-';
		for (int index = 0; index < groups[group]; index++) {
			cursor += sprintf(cursor, "%02x", uuid[byte++]);
		}
	}
	*cursor = 0;
}

#define HOST_MEMORY (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)

static void createBuffer(VkDevice device,
                         const VkPhysicalDeviceMemoryProperties* properties,
                         VkDeviceSize bytes,
                         VkBufferUsageFlags usage,
                         VkMemoryPropertyFlags wanted,
                         VkBuffer* buffer,
                         VkDeviceMemory* memory) {
	VkBufferCreateInfo bufferInfo = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO };
	bufferInfo.size = bytes;
	bufferInfo.usage = usage;
	CHECK(vkCreateBuffer(device, &bufferInfo, NULL, buffer));
	VkMemoryRequirements requirements;
	vkGetBufferMemoryRequirements(device, *buffer, &requirements);
	uint32_t type = UINT32_MAX;
	for (uint32_t candidate = 0; candidate < properties->memoryTypeCount && type == UINT32_MAX; candidate++) {
		if ((requirements.memoryTypeBits & (1u << candidate)) &&
		    (properties->memoryTypes[candidate].propertyFlags & wanted) == wanted) {
			type = candidate;
		}
	}
	if (type == UINT32_MAX) {
		fprintf(stderr, "no memory type with flags %#x\n", (unsigned)wanted);
		exit(2);
	}
	VkMemoryAllocateInfo allocateInfo = { VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO };
	allocateInfo.allocationSize = requirements.size;
	allocateInfo.memoryTypeIndex = type;
	CHECK(vkAllocateMemory(device, &allocateInfo, NULL, memory));
	CHECK(vkBindBufferMemory(device, *buffer, *memory, 0));
}

static int compareDouble(const void* a, const void* b) {
	double left = *(const double*)a, right = *(const double*)b;
	return (left > right) - (left < right);
}

int main(int argc, char** argv) {
	if (argc < 6) {
		fprintf(stderr, "usage: vk_run <kernel.spv> <device> <groups> <iterations> <name:size:key>...\n");
		return 2;
	}
	const char* spirvPath = argv[1];
	const char* deviceWanted = argv[2];
	uint32_t groups = (uint32_t)atoi(argv[3]);
	int iterations = atoi(argv[4]);
	int bufferCount = argc - 5;
	Buffer* buffers = calloc(bufferCount, sizeof(Buffer));
	for (int index = 0; index < bufferCount; index++) {
		Buffer* buffer = &buffers[index];
		if (sscanf(argv[5 + index],
		           "%63[^:]:%u:@%255[^+]+%ld",
		           buffer->name,
		           &buffer->size,
		           buffer->path,
		           &buffer->offset) == 4) {
			buffer->key = -2;
			continue;
		}
		if (sscanf(argv[5 + index], "%63[^:]:%u:%d", buffer->name, &buffer->size, &buffer->key) != 3) {
			fprintf(stderr, "bad buffer spec %s\n", argv[5 + index]);
			return 2;
		}
	}

	VkApplicationInfo application = { VK_STRUCTURE_TYPE_APPLICATION_INFO };
	application.apiVersion = VK_API_VERSION_1_3;
	VkInstanceCreateInfo instanceInfo = { VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO };
	instanceInfo.pApplicationInfo = &application;
	VkInstance instance;
	CHECK(vkCreateInstance(&instanceInfo, NULL, &instance));

	uint32_t physicalCount = 0;
	CHECK(vkEnumeratePhysicalDevices(instance, &physicalCount, NULL));
	VkPhysicalDevice* physicals = calloc(physicalCount, sizeof(VkPhysicalDevice));
	CHECK(vkEnumeratePhysicalDevices(instance, &physicalCount, physicals));
	VkPhysicalDevice physical = VK_NULL_HANDLE;
	char uuidText[64] = { 0 };
	char deviceName[VK_MAX_PHYSICAL_DEVICE_NAME_SIZE] = { 0 };
	for (uint32_t index = 0; index < physicalCount && physical == VK_NULL_HANDLE; index++) {
		VkPhysicalDeviceIDProperties identity = { VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ID_PROPERTIES };
		VkPhysicalDeviceProperties2 properties = { VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2 };
		properties.pNext = &identity;
		vkGetPhysicalDeviceProperties2(physicals[index], &properties);
		formatUuid(identity.deviceUUID, uuidText);
		if (strcmp(uuidText, deviceWanted) == 0 || strstr(properties.properties.deviceName, deviceWanted) != NULL) {
			physical = physicals[index];
			strcpy(deviceName, properties.properties.deviceName);
		}
	}
	if (physical == VK_NULL_HANDLE) {
		fprintf(stderr, "no device matches %s\n", deviceWanted);
		return 2;
	}

	uint32_t familyCount = 0;
	vkGetPhysicalDeviceQueueFamilyProperties(physical, &familyCount, NULL);
	VkQueueFamilyProperties* families = calloc(familyCount, sizeof(VkQueueFamilyProperties));
	vkGetPhysicalDeviceQueueFamilyProperties(physical, &familyCount, families);
	uint32_t family = UINT32_MAX;
	for (uint32_t index = 0; index < familyCount && family == UINT32_MAX; index++) {
		if (families[index].queueFlags & VK_QUEUE_COMPUTE_BIT) {
			family = index;
		}
	}
	float priority = 1.0f;
	VkDeviceQueueCreateInfo queueInfo = { VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO };
	queueInfo.queueFamilyIndex = family;
	queueInfo.queueCount = 1;
	queueInfo.pQueuePriorities = &priority;
	VkDeviceCreateInfo deviceInfo = { VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO };
	deviceInfo.queueCreateInfoCount = 1;
	deviceInfo.pQueueCreateInfos = &queueInfo;
	VkDevice device;
	CHECK(vkCreateDevice(physical, &deviceInfo, NULL, &device));
	VkQueue queue;
	vkGetDeviceQueue(device, family, 0, &queue);

	VkPhysicalDeviceMemoryProperties memoryProperties;
	vkGetPhysicalDeviceMemoryProperties(physical, &memoryProperties);
	for (int index = 0; index < bufferCount; index++) {
		Buffer* buffer = &buffers[index];
		VkDeviceSize bytes = (VkDeviceSize)buffer->size * 4;
		createBuffer(device,
		             &memoryProperties,
		             bytes,
		             VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT |
		                 VK_BUFFER_USAGE_TRANSFER_DST_BIT,
		             VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT,
		             &buffer->buffer,
		             &buffer->memory);
		createBuffer(device,
		             &memoryProperties,
		             bytes,
		             VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
		             HOST_MEMORY,
		             &buffer->upload,
		             &buffer->uploadMemory);
		createBuffer(device,
		             &memoryProperties,
		             bytes,
		             VK_BUFFER_USAGE_TRANSFER_DST_BIT,
		             HOST_MEMORY,
		             &buffer->download,
		             &buffer->downloadMemory);
		uint32_t* initial;
		CHECK(vkMapMemory(device, buffer->uploadMemory, 0, bytes, 0, (void**)&initial));
		for (uint32_t word = 0; word < buffer->size; word++) {
			initial[word] = buffer->key < 0 ? 0u : generateWord((uint32_t)buffer->key, word);
		}
		if (buffer->key == -2) {
			FILE* input = fopen(buffer->path, "rb");
			if (!input || fseek(input, buffer->offset, SEEK_SET) != 0 ||
			    fread(initial, 4, buffer->size, input) != buffer->size) {
				fprintf(stderr, "cannot read %u words of %s at %ld\n", buffer->size, buffer->path, buffer->offset);
				return 2;
			}
			fclose(input);
		}
		CHECK(vkMapMemory(device, buffer->downloadMemory, 0, bytes, 0, (void**)&buffer->words));
	}
	const char* pushText = getenv("VK_RUN_PUSH");
	uint32_t pushValue = pushText ? (uint32_t)strtoul(pushText, NULL, 0) : 0;
	VkPushConstantRange pushRange = { VK_SHADER_STAGE_COMPUTE_BIT, 0, 4 };

	VkDescriptorSetLayoutBinding* bindings = calloc(bufferCount, sizeof(VkDescriptorSetLayoutBinding));
	for (int index = 0; index < bufferCount; index++) {
		bindings[index].binding = (uint32_t)index;
		bindings[index].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		bindings[index].descriptorCount = 1;
		bindings[index].stageFlags = VK_SHADER_STAGE_COMPUTE_BIT;
	}
	VkDescriptorSetLayoutCreateInfo layoutInfo = { VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO };
	layoutInfo.bindingCount = (uint32_t)bufferCount;
	layoutInfo.pBindings = bindings;
	VkDescriptorSetLayout setLayout;
	CHECK(vkCreateDescriptorSetLayout(device, &layoutInfo, NULL, &setLayout));
	VkPipelineLayoutCreateInfo pipelineLayoutInfo = { VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO };
	pipelineLayoutInfo.setLayoutCount = 1;
	pipelineLayoutInfo.pSetLayouts = &setLayout;
	pipelineLayoutInfo.pushConstantRangeCount = pushText ? 1 : 0;
	pipelineLayoutInfo.pPushConstantRanges = &pushRange;
	VkPipelineLayout pipelineLayout;
	CHECK(vkCreatePipelineLayout(device, &pipelineLayoutInfo, NULL, &pipelineLayout));

	FILE* file = fopen(spirvPath, "rb");
	if (!file) {
		fprintf(stderr, "cannot open %s\n", spirvPath);
		return 2;
	}
	fseek(file, 0, SEEK_END);
	long spirvBytes = ftell(file);
	fseek(file, 0, SEEK_SET);
	uint32_t* spirv = malloc((size_t)spirvBytes);
	if (fread(spirv, 1, (size_t)spirvBytes, file) != (size_t)spirvBytes) {
		fprintf(stderr, "short read %s\n", spirvPath);
		return 2;
	}
	fclose(file);
	VkShaderModuleCreateInfo moduleInfo = { VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO };
	moduleInfo.codeSize = (size_t)spirvBytes;
	moduleInfo.pCode = spirv;
	VkShaderModule module;
	CHECK(vkCreateShaderModule(device, &moduleInfo, NULL, &module));
	VkComputePipelineCreateInfo pipelineInfo = { VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO };
	pipelineInfo.stage.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
	pipelineInfo.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
	pipelineInfo.stage.module = module;
	pipelineInfo.stage.pName = "main";
	pipelineInfo.layout = pipelineLayout;
	VkPipeline pipeline;
	CHECK(vkCreateComputePipelines(device, VK_NULL_HANDLE, 1, &pipelineInfo, NULL, &pipeline));

	VkDescriptorPoolSize poolSize = { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, (uint32_t)bufferCount };
	VkDescriptorPoolCreateInfo poolInfo = { VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO };
	poolInfo.maxSets = 1;
	poolInfo.poolSizeCount = 1;
	poolInfo.pPoolSizes = &poolSize;
	VkDescriptorPool pool;
	CHECK(vkCreateDescriptorPool(device, &poolInfo, NULL, &pool));
	VkDescriptorSetAllocateInfo setInfo = { VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO };
	setInfo.descriptorPool = pool;
	setInfo.descriptorSetCount = 1;
	setInfo.pSetLayouts = &setLayout;
	VkDescriptorSet set;
	CHECK(vkAllocateDescriptorSets(device, &setInfo, &set));
	VkDescriptorBufferInfo* bufferInfos = calloc(bufferCount, sizeof(VkDescriptorBufferInfo));
	VkWriteDescriptorSet* writes = calloc(bufferCount, sizeof(VkWriteDescriptorSet));
	for (int index = 0; index < bufferCount; index++) {
		bufferInfos[index].buffer = buffers[index].buffer;
		bufferInfos[index].range = VK_WHOLE_SIZE;
		writes[index].sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		writes[index].dstSet = set;
		writes[index].dstBinding = (uint32_t)index;
		writes[index].descriptorCount = 1;
		writes[index].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		writes[index].pBufferInfo = &bufferInfos[index];
	}
	vkUpdateDescriptorSets(device, (uint32_t)bufferCount, writes, 0, NULL);

	VkCommandPoolCreateInfo commandPoolInfo = { VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO };
	commandPoolInfo.queueFamilyIndex = family;
	VkCommandPool commandPool;
	CHECK(vkCreateCommandPool(device, &commandPoolInfo, NULL, &commandPool));
	VkCommandBufferAllocateInfo commandInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO };
	commandInfo.commandPool = commandPool;
	commandInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
	commandInfo.commandBufferCount = 1;
	VkCommandBuffer commands;
	CHECK(vkAllocateCommandBuffers(device, &commandInfo, &commands));
	VkCommandBufferBeginInfo beginInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
	VkQueryPoolCreateInfo queryInfo = { VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO };
	queryInfo.queryType = VK_QUERY_TYPE_TIMESTAMP;
	queryInfo.queryCount = 2;
	VkQueryPool queries;
	CHECK(vkCreateQueryPool(device, &queryInfo, NULL, &queries));
	CHECK(vkBeginCommandBuffer(commands, &beginInfo));
	vkCmdResetQueryPool(commands, queries, 0, 2);
	for (int index = 0; index < bufferCount; index++) {
		VkBufferCopy region = { 0, 0, (VkDeviceSize)buffers[index].size * 4 };
		vkCmdCopyBuffer(commands, buffers[index].upload, buffers[index].buffer, 1, &region);
	}
	VkMemoryBarrier uploaded = { VK_STRUCTURE_TYPE_MEMORY_BARRIER };
	uploaded.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
	uploaded.dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
	vkCmdPipelineBarrier(commands,
	                     VK_PIPELINE_STAGE_TRANSFER_BIT,
	                     VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
	                     0,
	                     1,
	                     &uploaded,
	                     0,
	                     NULL,
	                     0,
	                     NULL);
	vkCmdWriteTimestamp(commands, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, queries, 0);
	vkCmdBindPipeline(commands, VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
	vkCmdBindDescriptorSets(commands, VK_PIPELINE_BIND_POINT_COMPUTE, pipelineLayout, 0, 1, &set, 0, NULL);
	if (pushText) {
		vkCmdPushConstants(commands, pipelineLayout, VK_SHADER_STAGE_COMPUTE_BIT, 0, 4, &pushValue);
	}
	vkCmdDispatch(commands, groups, 1, 1);
	vkCmdWriteTimestamp(commands, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, queries, 1);
	VkMemoryBarrier computed = { VK_STRUCTURE_TYPE_MEMORY_BARRIER };
	computed.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
	computed.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
	vkCmdPipelineBarrier(commands,
	                     VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
	                     VK_PIPELINE_STAGE_TRANSFER_BIT,
	                     0,
	                     1,
	                     &computed,
	                     0,
	                     NULL,
	                     0,
	                     NULL);
	for (int index = 0; index < bufferCount; index++) {
		VkBufferCopy region = { 0, 0, (VkDeviceSize)buffers[index].size * 4 };
		vkCmdCopyBuffer(commands, buffers[index].buffer, buffers[index].download, 1, &region);
	}
	VkMemoryBarrier toHost = { VK_STRUCTURE_TYPE_MEMORY_BARRIER };
	toHost.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
	toHost.dstAccessMask = VK_ACCESS_HOST_READ_BIT;
	vkCmdPipelineBarrier(
	    commands, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &toHost, 0, NULL, 0, NULL);
	CHECK(vkEndCommandBuffer(commands));
	VkFenceCreateInfo fenceInfo = { VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
	VkFence fence;
	CHECK(vkCreateFence(device, &fenceInfo, NULL, &fence));
	VkSubmitInfo submit = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
	submit.commandBufferCount = 1;
	submit.pCommandBuffers = &commands;

	CHECK(vkQueueSubmit(queue, 1, &submit, fence));
	CHECK(vkWaitForFences(device, 1, &fence, VK_TRUE, UINT64_MAX));
	const char* kernelName = strrchr(spirvPath, '/') ? strrchr(spirvPath, '/') + 1 : spirvPath;
	char kernel[128];
	snprintf(kernel, sizeof(kernel), "%.*s", (int)(strcspn(kernelName, ".")), kernelName);
	for (int index = 0; index < bufferCount; index++) {
		printf("%s %s %016llx\n",
		       kernel,
		       buffers[index].name,
		       (unsigned long long)fnv1a(buffers[index].words, buffers[index].size));
	}

	VkPhysicalDeviceProperties deviceProperties;
	vkGetPhysicalDeviceProperties(physical, &deviceProperties);
	double timestampPeriod = deviceProperties.limits.timestampPeriod;
	const char* dumpDirectory = getenv("VK_RUN_DUMP");
	for (int index = 0; dumpDirectory && index < bufferCount; index++) {
		char dumpPath[512];
		snprintf(dumpPath, sizeof(dumpPath), "%s/%s.bin", dumpDirectory, buffers[index].name);
		FILE* output = fopen(dumpPath, "wb");
		if (!output || fwrite(buffers[index].words, 4, buffers[index].size, output) != buffers[index].size) {
			fprintf(stderr, "cannot write %s\n", dumpPath);
			return 2;
		}
		fclose(output);
	}

	if (iterations > 0) {
		double* samples = calloc((size_t)iterations, sizeof(double));
		for (int iteration = 0; iteration < iterations; iteration++) {
			CHECK(vkResetFences(device, 1, &fence));
			CHECK(vkQueueSubmit(queue, 1, &submit, fence));
			CHECK(vkWaitForFences(device, 1, &fence, VK_TRUE, UINT64_MAX));
			uint64_t stamps[2];
			CHECK(vkGetQueryPoolResults(
			    device, queries, 0, 2, sizeof stamps, stamps, 8, VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WAIT_BIT));
			samples[iteration] = (double)(stamps[1] - stamps[0]) * timestampPeriod / 1000.0;
		}
		qsort(samples, (size_t)iterations, sizeof(double), compareDouble);
		fprintf(stderr,
		        "%s on %s (%s): dispatch us min %.1f median %.1f p99 %.1f over %d\n",
		        kernel,
		        deviceName,
		        uuidText,
		        samples[0],
		        samples[iterations / 2],
		        samples[(int)(iterations * 0.99)],
		        iterations);
	}
	return 0;
}
