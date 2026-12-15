// serve.mjs <root> <host> <port> [discovery,...] -- a static file server for the cube-sandbox page, on Node 22
// with no npm packages. It serves files under <root> only, never a directory listing, and never caches, so a
// page swap (lab.sh page) is live on the next load. Given the netphysd discovery URLs, it is also the lab's
// discovery front, as the host's proxy is for the app: GET /discovery/<path> goes to each discovery in turn and
// the first answer wins, so a page given disc=http://<host>:<port>/discovery/cert-hash still finds an
// island's owner after the node it first reached is killed.
import { createServer } from "node:http";
import { readFile, stat } from "node:fs/promises";
import { extname, join, normalize, resolve, sep } from "node:path";

const [root = ".", host = "127.0.0.1", port = "8080", discovery = ""] = process.argv.slice(2);
const nodes = discovery.split(",").filter(Boolean);
const NODE_TIMEOUT_MS = 700; // three nodes stay inside the page's 2.5 s discovery timeout
const base = resolve(root);
const TYPES = {
	".html": "text/html; charset=utf-8",
	".js": "text/javascript; charset=utf-8",
	".mjs": "text/javascript; charset=utf-8",
	".css": "text/css; charset=utf-8",
	".json": "application/json; charset=utf-8",
	".svg": "image/svg+xml",
	".png": "image/png",
	".wasm": "application/wasm",
	".md": "text/markdown; charset=utf-8",
	".txt": "text/plain; charset=utf-8",
};

async function fileFor(urlPath) {
	const decoded = decodeURIComponent(urlPath.split("?")[0]);
	const candidate = resolve(base, "." + normalize("/" + decoded));
	if (candidate !== base && !candidate.startsWith(base + sep)) return null;
	const info = await stat(candidate).catch(() => null);
	if (info?.isDirectory()) return fileFor(join(decoded, "index.html"));
	return info?.isFile() ? candidate : null;
}

async function forward(request, response) { // the first discovery that answers, in slot order
	const rest = (request.url ?? "/").slice("/discovery".length);
	for (const node of nodes) {
		const answer = await fetch(node + rest, { signal: AbortSignal.timeout(NODE_TIMEOUT_MS), cache: "no-store" }).catch(() => null);
		if (!answer?.ok) continue;
		const body = Buffer.from(await answer.arrayBuffer().catch(() => new ArrayBuffer(0)));
		response.writeHead(200, { "content-type": answer.headers.get("content-type") ?? "application/json",
			"cache-control": "no-store", "access-control-allow-origin": "*" });
		response.end(body);
		return;
	}
	response.writeHead(502, { "content-type": "text/plain", "access-control-allow-origin": "*" }).end("no discovery answered");
}

createServer(async (request, response) => {
	if (nodes.length && (request.url === "/discovery" || request.url?.startsWith("/discovery/")) && request.method === "GET") {
		await forward(request, response);
		return;
	}
	const path = await fileFor(request.url ?? "/").catch(() => null);
	if (!path || (request.method !== "GET" && request.method !== "HEAD")) {
		response.writeHead(path ? 405 : 404, { "content-type": "text/plain" }).end(path ? "method" : "not found");
		return;
	}
	const body = await readFile(path);
	response.writeHead(200, {
		"content-type": TYPES[extname(path)] ?? "application/octet-stream",
		"cache-control": "no-store",
	});
	response.end(request.method === "HEAD" ? undefined : body);
}).listen(Number(port), host, () => console.log(`serving ${base} on http://${host}:${port}/`));
