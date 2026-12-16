L0:
push rbp                                    ; 55
mov rbp, rsp                                ; 4889E5
push rbx                                    ; 53
push r12                                    ; 4154
push r13                                    ; 4155
push r14                                    ; 4156
push r15                                    ; 4157
sub rsp, 120                                ; 4883EC78
mov rbx, rdi                                ; 4889FB
mov r12, rsi                                ; 4989F4
mov qword ptr [rbp-48], rdx                 ; 488955D0
mov qword ptr [rbp-56], rcx                 ; 48894DC8
mov r13, r8                                 ; 4D89C5
mov r14d, r9d                               ; 4589CE
cmp dword ptr [r13], 0                      ; 41837D0000
jle L5                                      ; 0F8E........
dec dword ptr [r13]                         ; 41FF4D00
cmp r14d, 0                                 ; 4183FE00
jle L6                                      ; 0F8E........
mov qword ptr [rbp-64], -1                  ; 48C745C0FFFFFFFF
mov qword ptr [rbp-72], -1                  ; 48C745B8FFFFFFFF
mov qword ptr [rbp-80], -1                  ; 48C745B0FFFFFFFF
mov rax, qword ptr [rbp-48]                 ; 488B45D0
cmp rax, -1                                 ; 4883F8FF
jz L8                                       ; 0F84........
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
cmp rcx, -1                                 ; 4883F9FF
jz L9                                       ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L7                                      ; 0F85........
jmp L8                                      ; E9........
L9:
mov qword ptr [rbp-64], rax                 ; 488945C0
L8:
mov rax, qword ptr [rbp-56]                 ; 488B45C8
cmp rax, -1                                 ; 4883F8FF
jz L10                                      ; 0F84........
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
cmp rcx, -1                                 ; 4883F9FF
jz L11                                      ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L7                                      ; 0F85........
jmp L10                                     ; E9........
L11:
mov qword ptr [rbp-72], rax                 ; 488945B8
L10:
mov rax, qword ptr [rbp-64]                 ; 488B45C0
cmp rax, -1                                 ; 4883F8FF
jz L12                                      ; 0F84........
mov rsi, rax                                ; 4889C6
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+56]                     ; FF5338
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov qword ptr [rbp-88], rcx                 ; 48894DA8
mov qword ptr [rbp-80], rax                 ; 488945B0
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx]                        ; FF13
mov qword ptr [rbp-96], rax                 ; 488945A0
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-96]                 ; 488B75A0
mov rdx, 1                                  ; 48C7C201000000
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov r8, qword ptr [rbp-72]                  ; 4C8B45B8
call qword ptr [rbx+48]                     ; FF5330
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-96]                 ; 488B75A0
call qword ptr [rbx+16]                     ; FF5310
mov qword ptr [rbp-104], rax                ; 48894598
mov qword ptr [rbp-112], 0                  ; 48C7459000000000
L13:
mov rax, qword ptr [rbp-112]                ; 488B4590
cmp rax, qword ptr [rbp-104]                ; 483B4598
jnl L14                                     ; 0F8D........
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-96]                 ; 488B75A0
mov rdx, qword ptr [rbp-112]                ; 488B5590
call qword ptr [rbx+24]                     ; FF5318
mov qword ptr [rbp-120], rax                ; 48894588
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-96]                 ; 488B75A0
mov rdx, qword ptr [rbp-112]                ; 488B5590
call qword ptr [rbx+32]                     ; FF5320
mov qword ptr [rbp-128], rax                ; 48894580
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov qword ptr [rbp-136], rcx                ; 48898D78FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L16                                      ; 0F84........
mov rdx, qword ptr [rbp-120]                ; 488B5588
cmp rcx, rdx                                ; 4839D1
jnz L15                                     ; 0F85........
jmp L17                                     ; E9........
L16:
mov rdx, qword ptr [rbp-120]                ; 488B5588
mov qword ptr [rbp-80], rdx                 ; 488955B0
L17:
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
mov qword ptr [rbp-144], rcx                ; 48898D70FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L18                                      ; 0F84........
mov rdx, qword ptr [rbp-128]                ; 488B5580
cmp rcx, rdx                                ; 4839D1
jnz L15                                     ; 0F85........
jmp L19                                     ; E9........
L18:
mov rdx, qword ptr [rbp-128]                ; 488B5580
mov qword ptr [rbp-72], rdx                 ; 488955B8
L19:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, qword ptr [rbp-64]                 ; 488B55C0
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
call qword ptr [rbx+40]                     ; FF5328
L15:
mov rcx, qword ptr [rbp-136]                ; 488B8D78FFFFFF
mov qword ptr [rbp-80], rcx                 ; 48894DB0
mov rcx, qword ptr [rbp-144]                ; 488B8D70FFFFFF
mov qword ptr [rbp-72], rcx                 ; 48894DB8
mov rax, qword ptr [rbp-112]                ; 488B4590
add rax, 1                                  ; 4883C001
mov qword ptr [rbp-112], rax                ; 48894590
jmp L13                                     ; E938FFFFFF
L14:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+8]                      ; FF5308
mov rcx, qword ptr [rbp-88]                 ; 488B4DA8
mov qword ptr [rbp-80], rcx                 ; 48894DB0
L12:
L7:
L6:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, 0                                  ; 48C7C200000000
mov rcx, qword ptr [rbp-48]                 ; 488B4DD0
mov r8, qword ptr [rbp-56]                  ; 4C8B45C8
call qword ptr [rbx+48]                     ; FF5330
L5:
add rsp, 120                                ; 4883C478
pop r15                                     ; 415F
pop r14                                     ; 415E
pop r13                                     ; 415D
pop r12                                     ; 415C
pop rbx                                     ; 5B
pop rbp                                     ; 5D
ret                                         ; C3
L1:
push rbp                                    ; 55
mov rbp, rsp                                ; 4889E5
push rbx                                    ; 53
push r12                                    ; 4154
push r13                                    ; 4155
push r14                                    ; 4156
push r15                                    ; 4157
sub rsp, 168                                ; 4881ECA8000000
mov rbx, rdi                                ; 4889FB
mov r12, rsi                                ; 4989F4
mov qword ptr [rbp-48], rdx                 ; 488955D0
mov qword ptr [rbp-56], rcx                 ; 48894DC8
mov r13, r8                                 ; 4D89C5
mov r14d, r9d                               ; 4589CE
cmp dword ptr [r13], 0                      ; 41837D0000
jle L20                                     ; 0F8E........
dec dword ptr [r13]                         ; 41FF4D00
cmp r14d, 0                                 ; 4183FE00
jle L21                                     ; 0F8E........
mov qword ptr [rbp-64], -1                  ; 48C745C0FFFFFFFF
mov qword ptr [rbp-72], -1                  ; 48C745B8FFFFFFFF
mov rax, qword ptr [rbp-48]                 ; 488B45D0
cmp rax, -1                                 ; 4883F8FF
jz L23                                      ; 0F84........
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
cmp rcx, -1                                 ; 4883F9FF
jz L24                                      ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L22                                     ; 0F85........
jmp L23                                     ; E9........
L24:
mov qword ptr [rbp-64], rax                 ; 488945C0
L23:
mov rax, qword ptr [rbp-56]                 ; 488B45C8
cmp rax, -1                                 ; 4883F8FF
jz L25                                      ; 0F84........
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
cmp rcx, -1                                 ; 4883F9FF
jz L26                                      ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L22                                     ; 0F85........
jmp L25                                     ; E9........
L26:
mov qword ptr [rbp-72], rax                 ; 488945B8
L25:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx]                        ; FF13
mov qword ptr [rbp-88], rax                 ; 488945A8
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, 3                                  ; 48C7C203000000
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
mov r8, qword ptr [rbp-64]                  ; 4C8B45C0
call qword ptr [rbx+48]                     ; FF5330
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
call qword ptr [rbx+16]                     ; FF5310
mov qword ptr [rbp-96], rax                 ; 488945A0
mov qword ptr [rbp-104], 0                  ; 48C7459800000000
L27:
mov rax, qword ptr [rbp-104]                ; 488B4598
cmp rax, qword ptr [rbp-96]                 ; 483B45A0
jnl L28                                     ; 0F8D........
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+24]                     ; FF5318
mov qword ptr [rbp-112], rax                ; 48894590
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+32]                     ; FF5320
mov qword ptr [rbp-120], rax                ; 48894588
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
mov qword ptr [rbp-128], rcx                ; 48894D80
cmp rcx, -1                                 ; 4883F9FF
jz L30                                      ; 0F84........
mov rdx, qword ptr [rbp-112]                ; 488B5590
cmp rcx, rdx                                ; 4839D1
jnz L29                                     ; 0F85........
jmp L31                                     ; E9........
L30:
mov rdx, qword ptr [rbp-112]                ; 488B5590
mov qword ptr [rbp-72], rdx                 ; 488955B8
L31:
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
mov qword ptr [rbp-136], rcx                ; 48898D78FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L32                                      ; 0F84........
mov rdx, qword ptr [rbp-120]                ; 488B5588
cmp rcx, rdx                                ; 4839D1
jnz L29                                     ; 0F85........
jmp L33                                     ; E9........
L32:
mov rdx, qword ptr [rbp-120]                ; 488B5588
mov qword ptr [rbp-64], rdx                 ; 488955C0
L33:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, qword ptr [rbp-64]                 ; 488B55C0
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
call qword ptr [rbx+40]                     ; FF5328
L29:
mov rcx, qword ptr [rbp-128]                ; 488B4D80
mov qword ptr [rbp-72], rcx                 ; 48894DB8
mov rcx, qword ptr [rbp-136]                ; 488B8D78FFFFFF
mov qword ptr [rbp-64], rcx                 ; 48894DC0
mov rax, qword ptr [rbp-104]                ; 488B4598
add rax, 1                                  ; 4883C001
mov qword ptr [rbp-104], rax                ; 48894598
jmp L27                                     ; E93EFFFFFF
L28:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+8]                      ; FF5308
L22:
mov qword ptr [rbp-64], -1                  ; 48C745C0FFFFFFFF
mov qword ptr [rbp-72], -1                  ; 48C745B8FFFFFFFF
mov qword ptr [rbp-80], -1                  ; 48C745B0FFFFFFFF
mov rax, qword ptr [rbp-48]                 ; 488B45D0
cmp rax, -1                                 ; 4883F8FF
jz L35                                      ; 0F84........
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
cmp rcx, -1                                 ; 4883F9FF
jz L36                                      ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L34                                     ; 0F85........
jmp L35                                     ; E9........
L36:
mov qword ptr [rbp-64], rax                 ; 488945C0
L35:
mov rax, qword ptr [rbp-56]                 ; 488B45C8
cmp rax, -1                                 ; 4883F8FF
jz L37                                      ; 0F84........
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
cmp rcx, -1                                 ; 4883F9FF
jz L38                                      ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L34                                     ; 0F85........
jmp L37                                     ; E9........
L38:
mov qword ptr [rbp-72], rax                 ; 488945B8
L37:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx]                        ; FF13
mov qword ptr [rbp-88], rax                 ; 488945A8
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, 4                                  ; 48C7C204000000
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
mov r8, qword ptr [rbp-80]                  ; 4C8B45B0
call qword ptr [rbx+48]                     ; FF5330
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
call qword ptr [rbx+16]                     ; FF5310
mov qword ptr [rbp-96], rax                 ; 488945A0
mov qword ptr [rbp-104], 0                  ; 48C7459800000000
L39:
mov rax, qword ptr [rbp-104]                ; 488B4598
cmp rax, qword ptr [rbp-96]                 ; 483B45A0
jnl L40                                     ; 0F8D........
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+24]                     ; FF5318
mov qword ptr [rbp-112], rax                ; 48894590
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+32]                     ; FF5320
mov qword ptr [rbp-120], rax                ; 48894588
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
mov qword ptr [rbp-128], rcx                ; 48894D80
cmp rcx, -1                                 ; 4883F9FF
jz L42                                      ; 0F84........
mov rdx, qword ptr [rbp-112]                ; 488B5590
cmp rcx, rdx                                ; 4839D1
jnz L41                                     ; 0F85........
jmp L43                                     ; E9........
L42:
mov rdx, qword ptr [rbp-112]                ; 488B5590
mov qword ptr [rbp-72], rdx                 ; 488955B8
L43:
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov qword ptr [rbp-136], rcx                ; 48898D78FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L44                                      ; 0F84........
mov rdx, qword ptr [rbp-120]                ; 488B5588
cmp rcx, rdx                                ; 4839D1
jnz L41                                     ; 0F85........
jmp L45                                     ; E9........
L44:
mov rdx, qword ptr [rbp-120]                ; 488B5588
mov qword ptr [rbp-80], rdx                 ; 488955B0
L45:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx]                        ; FF13
mov qword ptr [rbp-144], rax                ; 48898570FFFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, qword ptr [rbp-64]                 ; 488B55C0
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov r8, r13                                 ; 4D89E8
mov r9d, r14d                               ; 4589F1
dec r9d                                     ; 41FFC9
call L1                                     ; E8EEFCFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
call qword ptr [rbx+16]                     ; FF5310
mov qword ptr [rbp-152], rax                ; 48898568FFFFFF
mov qword ptr [rbp-160], 0                  ; 48C78560FFFFFF00000000
L46:
mov rax, qword ptr [rbp-160]                ; 488B8560FFFFFF
cmp rax, qword ptr [rbp-152]                ; 483B8568FFFFFF
jnl L47                                     ; 0F8D........
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, qword ptr [rbp-160]                ; 488B9560FFFFFF
call qword ptr [rbx+24]                     ; FF5318
mov qword ptr [rbp-168], rax                ; 48898558FFFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, qword ptr [rbp-160]                ; 488B9560FFFFFF
call qword ptr [rbx+32]                     ; FF5320
mov qword ptr [rbp-176], rax                ; 48898550FFFFFF
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
mov qword ptr [rbp-184], rcx                ; 48898D48FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L49                                      ; 0F84........
mov rdx, qword ptr [rbp-168]                ; 488B9558FFFFFF
cmp rcx, rdx                                ; 4839D1
jnz L48                                     ; 0F85........
jmp L50                                     ; E9........
L49:
mov rdx, qword ptr [rbp-168]                ; 488B9558FFFFFF
mov qword ptr [rbp-64], rdx                 ; 488955C0
L50:
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov qword ptr [rbp-192], rcx                ; 48898D40FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L51                                      ; 0F84........
mov rdx, qword ptr [rbp-176]                ; 488B9550FFFFFF
cmp rcx, rdx                                ; 4839D1
jnz L48                                     ; 0F85........
jmp L52                                     ; E9........
L51:
mov rdx, qword ptr [rbp-176]                ; 488B9550FFFFFF
mov qword ptr [rbp-80], rdx                 ; 488955B0
L52:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, qword ptr [rbp-64]                 ; 488B55C0
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
call qword ptr [rbx+40]                     ; FF5328
L48:
mov rcx, qword ptr [rbp-184]                ; 488B8D48FFFFFF
mov qword ptr [rbp-64], rcx                 ; 48894DC0
mov rcx, qword ptr [rbp-192]                ; 488B8D40FFFFFF
mov qword ptr [rbp-80], rcx                 ; 48894DB0
mov rax, qword ptr [rbp-160]                ; 488B8560FFFFFF
add rax, 1                                  ; 4883C001
mov qword ptr [rbp-160], rax                ; 48898560FFFFFF
jmp L46                                     ; E90EFFFFFF
L47:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+8]                      ; FF5308
L41:
mov rcx, qword ptr [rbp-128]                ; 488B4D80
mov qword ptr [rbp-72], rcx                 ; 48894DB8
mov rcx, qword ptr [rbp-136]                ; 488B8D78FFFFFF
mov qword ptr [rbp-80], rcx                 ; 48894DB0
mov rax, qword ptr [rbp-104]                ; 488B4598
add rax, 1                                  ; 4883C001
mov qword ptr [rbp-104], rax                ; 48894598
jmp L39                                     ; E90CFEFFFF
L40:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+8]                      ; FF5308
L34:
L21:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, 2                                  ; 48C7C202000000
mov rcx, qword ptr [rbp-48]                 ; 488B4DD0
mov r8, qword ptr [rbp-56]                  ; 4C8B45C8
call qword ptr [rbx+48]                     ; FF5330
L20:
add rsp, 168                                ; 4881C4A8000000
pop r15                                     ; 415F
pop r14                                     ; 415E
pop r13                                     ; 415D
pop r12                                     ; 415C
pop rbx                                     ; 5B
pop rbp                                     ; 5D
ret                                         ; C3
L2:
push rbp                                    ; 55
mov rbp, rsp                                ; 4889E5
push rbx                                    ; 53
push r12                                    ; 4154
push r13                                    ; 4155
push r14                                    ; 4156
push r15                                    ; 4157
sub rsp, 168                                ; 4881ECA8000000
mov rbx, rdi                                ; 4889FB
mov r12, rsi                                ; 4989F4
mov qword ptr [rbp-48], rdx                 ; 488955D0
mov qword ptr [rbp-56], rcx                 ; 48894DC8
mov r13, r8                                 ; 4D89C5
mov r14d, r9d                               ; 4589CE
cmp dword ptr [r13], 0                      ; 41837D0000
jle L53                                     ; 0F8E........
dec dword ptr [r13]                         ; 41FF4D00
cmp r14d, 0                                 ; 4183FE00
jle L54                                     ; 0F8E........
mov qword ptr [rbp-64], -1                  ; 48C745C0FFFFFFFF
mov qword ptr [rbp-72], -1                  ; 48C745B8FFFFFFFF
mov qword ptr [rbp-80], -1                  ; 48C745B0FFFFFFFF
mov rax, qword ptr [rbp-48]                 ; 488B45D0
cmp rax, -1                                 ; 4883F8FF
jz L56                                      ; 0F84........
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
cmp rcx, -1                                 ; 4883F9FF
jz L57                                      ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L55                                     ; 0F85........
jmp L56                                     ; E9........
L57:
mov qword ptr [rbp-64], rax                 ; 488945C0
L56:
mov rax, qword ptr [rbp-56]                 ; 488B45C8
cmp rax, -1                                 ; 4883F8FF
jz L58                                      ; 0F84........
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
cmp rcx, -1                                 ; 4883F9FF
jz L59                                      ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L55                                     ; 0F85........
jmp L58                                     ; E9........
L59:
mov qword ptr [rbp-72], rax                 ; 488945B8
L58:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx]                        ; FF13
mov qword ptr [rbp-88], rax                 ; 488945A8
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-64]                 ; 488B55C0
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov r8, r13                                 ; 4D89E8
mov r9d, r14d                               ; 4589F1
dec r9d                                     ; 41FFC9
call L2                                     ; E825FFFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
call qword ptr [rbx+16]                     ; FF5310
mov qword ptr [rbp-96], rax                 ; 488945A0
mov qword ptr [rbp-104], 0                  ; 48C7459800000000
L60:
mov rax, qword ptr [rbp-104]                ; 488B4598
cmp rax, qword ptr [rbp-96]                 ; 483B45A0
jnl L61                                     ; 0F8D........
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+24]                     ; FF5318
mov qword ptr [rbp-112], rax                ; 48894590
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+32]                     ; FF5320
mov qword ptr [rbp-120], rax                ; 48894588
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
mov qword ptr [rbp-128], rcx                ; 48894D80
cmp rcx, -1                                 ; 4883F9FF
jz L63                                      ; 0F84........
mov rdx, qword ptr [rbp-112]                ; 488B5590
cmp rcx, rdx                                ; 4839D1
jnz L62                                     ; 0F85........
jmp L64                                     ; E9........
L63:
mov rdx, qword ptr [rbp-112]                ; 488B5590
mov qword ptr [rbp-64], rdx                 ; 488955C0
L64:
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov qword ptr [rbp-136], rcx                ; 48898D78FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L65                                      ; 0F84........
mov rdx, qword ptr [rbp-120]                ; 488B5588
cmp rcx, rdx                                ; 4839D1
jnz L62                                     ; 0F85........
jmp L66                                     ; E9........
L65:
mov rdx, qword ptr [rbp-120]                ; 488B5588
mov qword ptr [rbp-80], rdx                 ; 488955B0
L66:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx]                        ; FF13
mov qword ptr [rbp-144], rax                ; 48898570FFFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, 6                                  ; 48C7C206000000
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov r8, qword ptr [rbp-72]                  ; 4C8B45B8
call qword ptr [rbx+48]                     ; FF5330
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
call qword ptr [rbx+16]                     ; FF5310
mov qword ptr [rbp-152], rax                ; 48898568FFFFFF
mov qword ptr [rbp-160], 0                  ; 48C78560FFFFFF00000000
L67:
mov rax, qword ptr [rbp-160]                ; 488B8560FFFFFF
cmp rax, qword ptr [rbp-152]                ; 483B8568FFFFFF
jnl L68                                     ; 0F8D........
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, qword ptr [rbp-160]                ; 488B9560FFFFFF
call qword ptr [rbx+24]                     ; FF5318
mov qword ptr [rbp-168], rax                ; 48898558FFFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, qword ptr [rbp-160]                ; 488B9560FFFFFF
call qword ptr [rbx+32]                     ; FF5320
mov qword ptr [rbp-176], rax                ; 48898550FFFFFF
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov qword ptr [rbp-184], rcx                ; 48898D48FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L70                                      ; 0F84........
mov rdx, qword ptr [rbp-168]                ; 488B9558FFFFFF
cmp rcx, rdx                                ; 4839D1
jnz L69                                     ; 0F85........
jmp L71                                     ; E9........
L70:
mov rdx, qword ptr [rbp-168]                ; 488B9558FFFFFF
mov qword ptr [rbp-80], rdx                 ; 488955B0
L71:
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
mov qword ptr [rbp-192], rcx                ; 48898D40FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L72                                      ; 0F84........
mov rdx, qword ptr [rbp-176]                ; 488B9550FFFFFF
cmp rcx, rdx                                ; 4839D1
jnz L69                                     ; 0F85........
jmp L73                                     ; E9........
L72:
mov rdx, qword ptr [rbp-176]                ; 488B9550FFFFFF
mov qword ptr [rbp-72], rdx                 ; 488955B8
L73:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, qword ptr [rbp-64]                 ; 488B55C0
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
call qword ptr [rbx+40]                     ; FF5328
L69:
mov rcx, qword ptr [rbp-184]                ; 488B8D48FFFFFF
mov qword ptr [rbp-80], rcx                 ; 48894DB0
mov rcx, qword ptr [rbp-192]                ; 488B8D40FFFFFF
mov qword ptr [rbp-72], rcx                 ; 48894DB8
mov rax, qword ptr [rbp-160]                ; 488B8560FFFFFF
add rax, 1                                  ; 4883C001
mov qword ptr [rbp-160], rax                ; 48898560FFFFFF
jmp L67                                     ; E90EFFFFFF
L68:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+8]                      ; FF5308
L62:
mov rcx, qword ptr [rbp-128]                ; 488B4D80
mov qword ptr [rbp-64], rcx                 ; 48894DC0
mov rcx, qword ptr [rbp-136]                ; 488B8D78FFFFFF
mov qword ptr [rbp-80], rcx                 ; 48894DB0
mov rax, qword ptr [rbp-104]                ; 488B4598
add rax, 1                                  ; 4883C001
mov qword ptr [rbp-104], rax                ; 48894598
jmp L60                                     ; E910FEFFFF
L61:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+8]                      ; FF5308
L55:
L54:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, 5                                  ; 48C7C205000000
mov rcx, qword ptr [rbp-48]                 ; 488B4DD0
mov r8, qword ptr [rbp-56]                  ; 4C8B45C8
call qword ptr [rbx+48]                     ; FF5330
L53:
add rsp, 168                                ; 4881C4A8000000
pop r15                                     ; 415F
pop r14                                     ; 415E
pop r13                                     ; 415D
pop r12                                     ; 415C
pop rbx                                     ; 5B
pop rbp                                     ; 5D
ret                                         ; C3
L3:
push rbp                                    ; 55
mov rbp, rsp                                ; 4889E5
push rbx                                    ; 53
push r12                                    ; 4154
push r13                                    ; 4155
push r14                                    ; 4156
push r15                                    ; 4157
sub rsp, 168                                ; 4881ECA8000000
mov rbx, rdi                                ; 4889FB
mov r12, rsi                                ; 4989F4
mov qword ptr [rbp-48], rdx                 ; 488955D0
mov qword ptr [rbp-56], rcx                 ; 48894DC8
mov r13, r8                                 ; 4D89C5
mov r14d, r9d                               ; 4589CE
cmp dword ptr [r13], 0                      ; 41837D0000
jle L74                                     ; 0F8E........
dec dword ptr [r13]                         ; 41FF4D00
cmp r14d, 0                                 ; 4183FE00
jle L75                                     ; 0F8E........
mov qword ptr [rbp-64], -1                  ; 48C745C0FFFFFFFF
mov qword ptr [rbp-72], -1                  ; 48C745B8FFFFFFFF
mov qword ptr [rbp-80], -1                  ; 48C745B0FFFFFFFF
mov rax, qword ptr [rbp-48]                 ; 488B45D0
cmp rax, -1                                 ; 4883F8FF
jz L77                                      ; 0F84........
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
cmp rcx, -1                                 ; 4883F9FF
jz L78                                      ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L76                                     ; 0F85........
jmp L77                                     ; E9........
L78:
mov qword ptr [rbp-64], rax                 ; 488945C0
L77:
mov rax, qword ptr [rbp-56]                 ; 488B45C8
cmp rax, -1                                 ; 4883F8FF
jz L79                                      ; 0F84........
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
cmp rcx, -1                                 ; 4883F9FF
jz L80                                      ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L76                                     ; 0F85........
jmp L79                                     ; E9........
L80:
mov qword ptr [rbp-72], rax                 ; 488945B8
L79:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx]                        ; FF13
mov qword ptr [rbp-88], rax                 ; 488945A8
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-64]                 ; 488B55C0
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov r8, r13                                 ; 4D89E8
mov r9d, r14d                               ; 4589F1
dec r9d                                     ; 41FFC9
call L2                                     ; E814FCFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
call qword ptr [rbx+16]                     ; FF5310
mov qword ptr [rbp-96], rax                 ; 488945A0
mov qword ptr [rbp-104], 0                  ; 48C7459800000000
L81:
mov rax, qword ptr [rbp-104]                ; 488B4598
cmp rax, qword ptr [rbp-96]                 ; 483B45A0
jnl L82                                     ; 0F8D........
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+24]                     ; FF5318
mov qword ptr [rbp-112], rax                ; 48894590
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+32]                     ; FF5320
mov qword ptr [rbp-120], rax                ; 48894588
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
mov qword ptr [rbp-128], rcx                ; 48894D80
cmp rcx, -1                                 ; 4883F9FF
jz L84                                      ; 0F84........
mov rdx, qword ptr [rbp-112]                ; 488B5590
cmp rcx, rdx                                ; 4839D1
jnz L83                                     ; 0F85........
jmp L85                                     ; E9........
L84:
mov rdx, qword ptr [rbp-112]                ; 488B5590
mov qword ptr [rbp-64], rdx                 ; 488955C0
L85:
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov qword ptr [rbp-136], rcx                ; 48898D78FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L86                                      ; 0F84........
mov rdx, qword ptr [rbp-120]                ; 488B5588
cmp rcx, rdx                                ; 4839D1
jnz L83                                     ; 0F85........
jmp L87                                     ; E9........
L86:
mov rdx, qword ptr [rbp-120]                ; 488B5588
mov qword ptr [rbp-80], rdx                 ; 488955B0
L87:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx]                        ; FF13
mov qword ptr [rbp-144], rax                ; 48898570FFFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, 8                                  ; 48C7C208000000
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov r8, qword ptr [rbp-72]                  ; 4C8B45B8
call qword ptr [rbx+48]                     ; FF5330
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
call qword ptr [rbx+16]                     ; FF5310
mov qword ptr [rbp-152], rax                ; 48898568FFFFFF
mov qword ptr [rbp-160], 0                  ; 48C78560FFFFFF00000000
L88:
mov rax, qword ptr [rbp-160]                ; 488B8560FFFFFF
cmp rax, qword ptr [rbp-152]                ; 483B8568FFFFFF
jnl L89                                     ; 0F8D........
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, qword ptr [rbp-160]                ; 488B9560FFFFFF
call qword ptr [rbx+24]                     ; FF5318
mov qword ptr [rbp-168], rax                ; 48898558FFFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, qword ptr [rbp-160]                ; 488B9560FFFFFF
call qword ptr [rbx+32]                     ; FF5320
mov qword ptr [rbp-176], rax                ; 48898550FFFFFF
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov qword ptr [rbp-184], rcx                ; 48898D48FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L91                                      ; 0F84........
mov rdx, qword ptr [rbp-168]                ; 488B9558FFFFFF
cmp rcx, rdx                                ; 4839D1
jnz L90                                     ; 0F85........
jmp L92                                     ; E9........
L91:
mov rdx, qword ptr [rbp-168]                ; 488B9558FFFFFF
mov qword ptr [rbp-80], rdx                 ; 488955B0
L92:
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
mov qword ptr [rbp-192], rcx                ; 48898D40FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L93                                      ; 0F84........
mov rdx, qword ptr [rbp-176]                ; 488B9550FFFFFF
cmp rcx, rdx                                ; 4839D1
jnz L90                                     ; 0F85........
jmp L94                                     ; E9........
L93:
mov rdx, qword ptr [rbp-176]                ; 488B9550FFFFFF
mov qword ptr [rbp-72], rdx                 ; 488955B8
L94:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, qword ptr [rbp-64]                 ; 488B55C0
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
call qword ptr [rbx+40]                     ; FF5328
L90:
mov rcx, qword ptr [rbp-184]                ; 488B8D48FFFFFF
mov qword ptr [rbp-80], rcx                 ; 48894DB0
mov rcx, qword ptr [rbp-192]                ; 488B8D40FFFFFF
mov qword ptr [rbp-72], rcx                 ; 48894DB8
mov rax, qword ptr [rbp-160]                ; 488B8560FFFFFF
add rax, 1                                  ; 4883C001
mov qword ptr [rbp-160], rax                ; 48898560FFFFFF
jmp L88                                     ; E90EFFFFFF
L89:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+8]                      ; FF5308
L83:
mov rcx, qword ptr [rbp-128]                ; 488B4D80
mov qword ptr [rbp-64], rcx                 ; 48894DC0
mov rcx, qword ptr [rbp-136]                ; 488B8D78FFFFFF
mov qword ptr [rbp-80], rcx                 ; 48894DB0
mov rax, qword ptr [rbp-104]                ; 488B4598
add rax, 1                                  ; 4883C001
mov qword ptr [rbp-104], rax                ; 48894598
jmp L81                                     ; E910FEFFFF
L82:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+8]                      ; FF5308
L76:
L75:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, 7                                  ; 48C7C207000000
mov rcx, qword ptr [rbp-48]                 ; 488B4DD0
mov r8, qword ptr [rbp-56]                  ; 4C8B45C8
call qword ptr [rbx+48]                     ; FF5330
L74:
add rsp, 168                                ; 4881C4A8000000
pop r15                                     ; 415F
pop r14                                     ; 415E
pop r13                                     ; 415D
pop r12                                     ; 415C
pop rbx                                     ; 5B
pop rbp                                     ; 5D
ret                                         ; C3
L4:
push rbp                                    ; 55
mov rbp, rsp                                ; 4889E5
push rbx                                    ; 53
push r12                                    ; 4154
push r13                                    ; 4155
push r14                                    ; 4156
push r15                                    ; 4157
sub rsp, 168                                ; 4881ECA8000000
mov rbx, rdi                                ; 4889FB
mov r12, rsi                                ; 4989F4
mov qword ptr [rbp-48], rdx                 ; 488955D0
mov qword ptr [rbp-56], rcx                 ; 48894DC8
mov r13, r8                                 ; 4D89C5
mov r14d, r9d                               ; 4589CE
cmp dword ptr [r13], 0                      ; 41837D0000
jle L95                                     ; 0F8E........
dec dword ptr [r13]                         ; 41FF4D00
cmp r14d, 0                                 ; 4183FE00
jle L96                                     ; 0F8E........
mov qword ptr [rbp-64], -1                  ; 48C745C0FFFFFFFF
mov qword ptr [rbp-72], -1                  ; 48C745B8FFFFFFFF
mov rax, qword ptr [rbp-48]                 ; 488B45D0
cmp rax, -1                                 ; 4883F8FF
jz L98                                      ; 0F84........
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
cmp rcx, -1                                 ; 4883F9FF
jz L99                                      ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L97                                     ; 0F85........
jmp L98                                     ; E9........
L99:
mov qword ptr [rbp-64], rax                 ; 488945C0
L98:
mov rax, qword ptr [rbp-56]                 ; 488B45C8
cmp rax, -1                                 ; 4883F8FF
jz L100                                     ; 0F84........
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
cmp rcx, -1                                 ; 4883F9FF
jz L101                                     ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L97                                     ; 0F85........
jmp L100                                    ; E9........
L101:
mov qword ptr [rbp-72], rax                 ; 488945B8
L100:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx]                        ; FF13
mov qword ptr [rbp-88], rax                 ; 488945A8
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, 10                                 ; 48C7C20A000000
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
mov r8, qword ptr [rbp-72]                  ; 4C8B45B8
call qword ptr [rbx+48]                     ; FF5330
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
call qword ptr [rbx+16]                     ; FF5310
mov qword ptr [rbp-96], rax                 ; 488945A0
mov qword ptr [rbp-104], 0                  ; 48C7459800000000
L102:
mov rax, qword ptr [rbp-104]                ; 488B4598
cmp rax, qword ptr [rbp-96]                 ; 483B45A0
jnl L103                                    ; 0F8D........
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+24]                     ; FF5318
mov qword ptr [rbp-112], rax                ; 48894590
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+32]                     ; FF5320
mov qword ptr [rbp-120], rax                ; 48894588
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
mov qword ptr [rbp-128], rcx                ; 48894D80
cmp rcx, -1                                 ; 4883F9FF
jz L105                                     ; 0F84........
mov rdx, qword ptr [rbp-112]                ; 488B5590
cmp rcx, rdx                                ; 4839D1
jnz L104                                    ; 0F85........
jmp L106                                    ; E9........
L105:
mov rdx, qword ptr [rbp-112]                ; 488B5590
mov qword ptr [rbp-64], rdx                 ; 488955C0
L106:
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
mov qword ptr [rbp-136], rcx                ; 48898D78FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L107                                     ; 0F84........
mov rdx, qword ptr [rbp-120]                ; 488B5588
cmp rcx, rdx                                ; 4839D1
jnz L104                                    ; 0F85........
jmp L108                                    ; E9........
L107:
mov rdx, qword ptr [rbp-120]                ; 488B5588
mov qword ptr [rbp-72], rdx                 ; 488955B8
L108:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, qword ptr [rbp-64]                 ; 488B55C0
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
call qword ptr [rbx+40]                     ; FF5328
L104:
mov rcx, qword ptr [rbp-128]                ; 488B4D80
mov qword ptr [rbp-64], rcx                 ; 48894DC0
mov rcx, qword ptr [rbp-136]                ; 488B8D78FFFFFF
mov qword ptr [rbp-72], rcx                 ; 48894DB8
mov rax, qword ptr [rbp-104]                ; 488B4598
add rax, 1                                  ; 4883C001
mov qword ptr [rbp-104], rax                ; 48894598
jmp L102                                    ; E93EFFFFFF
L103:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+8]                      ; FF5308
L97:
mov qword ptr [rbp-64], -1                  ; 48C745C0FFFFFFFF
mov qword ptr [rbp-72], -1                  ; 48C745B8FFFFFFFF
mov qword ptr [rbp-80], -1                  ; 48C745B0FFFFFFFF
mov rax, qword ptr [rbp-48]                 ; 488B45D0
cmp rax, -1                                 ; 4883F8FF
jz L110                                     ; 0F84........
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
cmp rcx, -1                                 ; 4883F9FF
jz L111                                     ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L109                                    ; 0F85........
jmp L110                                    ; E9........
L111:
mov qword ptr [rbp-64], rax                 ; 488945C0
L110:
mov rax, qword ptr [rbp-56]                 ; 488B45C8
cmp rax, -1                                 ; 4883F8FF
jz L112                                     ; 0F84........
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
cmp rcx, -1                                 ; 4883F9FF
jz L113                                     ; 0F84........
cmp rcx, rax                                ; 4839C1
jnz L109                                    ; 0F85........
jmp L112                                    ; E9........
L113:
mov qword ptr [rbp-72], rax                 ; 488945B8
L112:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx]                        ; FF13
mov qword ptr [rbp-88], rax                 ; 488945A8
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, 10                                 ; 48C7C20A000000
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
mov r8, qword ptr [rbp-80]                  ; 4C8B45B0
call qword ptr [rbx+48]                     ; FF5330
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
call qword ptr [rbx+16]                     ; FF5310
mov qword ptr [rbp-96], rax                 ; 488945A0
mov qword ptr [rbp-104], 0                  ; 48C7459800000000
L114:
mov rax, qword ptr [rbp-104]                ; 488B4598
cmp rax, qword ptr [rbp-96]                 ; 483B45A0
jnl L115                                    ; 0F8D........
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+24]                     ; FF5318
mov qword ptr [rbp-112], rax                ; 48894590
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-88]                 ; 488B75A8
mov rdx, qword ptr [rbp-104]                ; 488B5598
call qword ptr [rbx+32]                     ; FF5320
mov qword ptr [rbp-120], rax                ; 48894588
mov rcx, qword ptr [rbp-64]                 ; 488B4DC0
mov qword ptr [rbp-128], rcx                ; 48894D80
cmp rcx, -1                                 ; 4883F9FF
jz L117                                     ; 0F84........
mov rdx, qword ptr [rbp-112]                ; 488B5590
cmp rcx, rdx                                ; 4839D1
jnz L116                                    ; 0F85........
jmp L118                                    ; E9........
L117:
mov rdx, qword ptr [rbp-112]                ; 488B5590
mov qword ptr [rbp-64], rdx                 ; 488955C0
L118:
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov qword ptr [rbp-136], rcx                ; 48898D78FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L119                                     ; 0F84........
mov rdx, qword ptr [rbp-120]                ; 488B5588
cmp rcx, rdx                                ; 4839D1
jnz L116                                    ; 0F85........
jmp L120                                    ; E9........
L119:
mov rdx, qword ptr [rbp-120]                ; 488B5588
mov qword ptr [rbp-80], rdx                 ; 488955B0
L120:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx]                        ; FF13
mov qword ptr [rbp-144], rax                ; 48898570FFFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, qword ptr [rbp-80]                 ; 488B55B0
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
mov r8, r13                                 ; 4D89E8
mov r9d, r14d                               ; 4589F1
dec r9d                                     ; 41FFC9
call L4                                     ; E8EEFCFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
call qword ptr [rbx+16]                     ; FF5310
mov qword ptr [rbp-152], rax                ; 48898568FFFFFF
mov qword ptr [rbp-160], 0                  ; 48C78560FFFFFF00000000
L121:
mov rax, qword ptr [rbp-160]                ; 488B8560FFFFFF
cmp rax, qword ptr [rbp-152]                ; 483B8568FFFFFF
jnl L122                                    ; 0F8D........
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, qword ptr [rbp-160]                ; 488B9560FFFFFF
call qword ptr [rbx+24]                     ; FF5318
mov qword ptr [rbp-168], rax                ; 48898558FFFFFF
mov rdi, rbx                                ; 4889DF
mov rsi, qword ptr [rbp-144]                ; 488BB570FFFFFF
mov rdx, qword ptr [rbp-160]                ; 488B9560FFFFFF
call qword ptr [rbx+32]                     ; FF5320
mov qword ptr [rbp-176], rax                ; 48898550FFFFFF
mov rcx, qword ptr [rbp-80]                 ; 488B4DB0
mov qword ptr [rbp-184], rcx                ; 48898D48FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L124                                     ; 0F84........
mov rdx, qword ptr [rbp-168]                ; 488B9558FFFFFF
cmp rcx, rdx                                ; 4839D1
jnz L123                                    ; 0F85........
jmp L125                                    ; E9........
L124:
mov rdx, qword ptr [rbp-168]                ; 488B9558FFFFFF
mov qword ptr [rbp-80], rdx                 ; 488955B0
L125:
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
mov qword ptr [rbp-192], rcx                ; 48898D40FFFFFF
cmp rcx, -1                                 ; 4883F9FF
jz L126                                     ; 0F84........
mov rdx, qword ptr [rbp-176]                ; 488B9550FFFFFF
cmp rcx, rdx                                ; 4839D1
jnz L123                                    ; 0F85........
jmp L127                                    ; E9........
L126:
mov rdx, qword ptr [rbp-176]                ; 488B9550FFFFFF
mov qword ptr [rbp-72], rdx                 ; 488955B8
L127:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, qword ptr [rbp-64]                 ; 488B55C0
mov rcx, qword ptr [rbp-72]                 ; 488B4DB8
call qword ptr [rbx+40]                     ; FF5328
L123:
mov rcx, qword ptr [rbp-184]                ; 488B8D48FFFFFF
mov qword ptr [rbp-80], rcx                 ; 48894DB0
mov rcx, qword ptr [rbp-192]                ; 488B8D40FFFFFF
mov qword ptr [rbp-72], rcx                 ; 48894DB8
mov rax, qword ptr [rbp-160]                ; 488B8560FFFFFF
add rax, 1                                  ; 4883C001
mov qword ptr [rbp-160], rax                ; 48898560FFFFFF
jmp L121                                    ; E90EFFFFFF
L122:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+8]                      ; FF5308
L116:
mov rcx, qword ptr [rbp-128]                ; 488B4D80
mov qword ptr [rbp-64], rcx                 ; 48894DC0
mov rcx, qword ptr [rbp-136]                ; 488B8D78FFFFFF
mov qword ptr [rbp-80], rcx                 ; 48894DB0
mov rax, qword ptr [rbp-104]                ; 488B4598
add rax, 1                                  ; 4883C001
mov qword ptr [rbp-104], rax                ; 48894598
jmp L114                                    ; E90CFEFFFF
L115:
mov rdi, rbx                                ; 4889DF
call qword ptr [rbx+8]                      ; FF5308
L109:
L96:
mov rdi, rbx                                ; 4889DF
mov rsi, r12                                ; 4C89E6
mov rdx, 9                                  ; 48C7C209000000
mov rcx, qword ptr [rbp-48]                 ; 488B4DD0
mov r8, qword ptr [rbp-56]                  ; 4C8B45C8
call qword ptr [rbx+48]                     ; FF5330
L95:
add rsp, 168                                ; 4881C4A8000000
pop r15                                     ; 415F
pop r14                                     ; 415E
pop r13                                     ; 415D
pop r12                                     ; 415C
pop rbx                                     ; 5B
pop rbp                                     ; 5D
ret                                         ; C3
