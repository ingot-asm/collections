# ============================================================================
#  Illuminate\Support\Collection (x86-64 port of Collection.arm64.s) — D6.
#  Contract: ENGINE.md "Collection".
#
#  A Collection is a V_ARRAY whose ARR has ARRF_COLL: its entries are the
#  items. It is an object: holders share it (_core_arr_cow never copies it), so
#  push/put/forget/transform... change it in place for everyone; methods that
#  return a new collection build a new array. JSON, counting, foreach,
#  $c[k] and isset() see the items like an array's.
#
#  Entry points (the module's whole API):
#    (t,a,b) _collections_method(recv_slot, name_ptr, name_len, argv, argc)
#    (t,a,b) _collections_construct(argv, argc)      new Collection($items)
#    (ptr,len) _collections_to_str(t,a,b)            __toString (toJson)
#    (t,a,b) _collections_prop(t,a,b, name_ptr, name_len)   __get: throws
#    helper handlers (Support/registry.s): _collections_fn_collect, _collections_fn_make, _collections_fn_wrap,
#      _collections_fn_empty, _collections_fn_times, _collections_fn_range   (argv, argc)
#
#  Register map (arm64 -> x86-64): x19 rbx, x20 r12, x21 r13, x22 r14,
#  x23 r15; x24..x28 live in the ENTER frame at [rbp + S24 .. S28].
#  Values travel in rax/rdx/rcx (results) and rdi/rsi/rdx, rcx/r8/r9
#  (arguments). Method handlers are (t,a,b) h(recv_slot, argv, argc); in
#  them rbx = the items (ARR*), r12 = argv, r13 = argc.
#  c_set takes its 7th argument (the value's b) in r10.
# ============================================================================
.include "ingot.inc"

.equ S24, -48
.equ S25, -56
.equ S26, -64
.equ S27, -72
.equ S28, -80
.equ SLOTS, 48                      /* ENTER locals covering S24..S28 */

# --- method handler frame and results ---------------------------------------
.macro CM name
\name:
    ENTER SLOTS
    mov rbx, qword ptr [rdi + SLOT_A]
    mov r12, rsi
    mov r13, rdx
.endm

# \reg = address of argument \i
.macro ARGP reg, i
    lea \reg, [r12 + (\i * SLOT_SIZE)]
.endm

# argument \i as (rdi, rsi, rdx)
.macro ARGV i
    mov rdi, qword ptr [r12 + (\i * SLOT_SIZE)]
    mov rsi, qword ptr [r12 + (\i * SLOT_SIZE + 8)]
    mov rdx, qword ptr [r12 + (\i * SLOT_SIZE + 16)]
.endm

# jump to \label when argument \i was not passed
.macro NOARG i, label
    cmp r13, (\i + 1)
    jb \label
.endm

.macro RET_ARR reg                  # a collection / array: V_ARRAY \reg
    mov rdx, \reg
    mov eax, V_ARRAY
    xor ecx, ecx
    LEAVE
.endm

.macro RET_NULL
    mov eax, V_NULL
    xor edx, edx
    xor ecx, ecx
    LEAVE
.endm

.macro RET_BOOL reg                 # \reg = 0 / nonzero
    xor edx, edx
    test \reg, \reg
    setne dl
    mov eax, V_BOOL
    xor ecx, ecx
    LEAVE
.endm

.macro RET_INT reg
    mov rdx, \reg
    mov eax, V_INT
    xor ecx, ecx
    LEAVE
.endm

# \reg = entry \i of the array in \arr (\arr, \i registers; \reg != \i)
.macro ENTP reg, arr, i
    imul \reg, \i, ENT_SIZE
    add \reg, qword ptr [\arr + ARR_ENTRIES]
.endm

# jump to \label when an error / exception is pending
.macro IF_ERR_C label
    cmp qword ptr fs:[T_val_error], 0
    jne \label
.endm

# (t,a,b) = the value of the slot at \reg (+\off); \reg may be rax
.macro LDV reg, off=0
    mov rdx, qword ptr [\reg + \off + 8]
    mov rcx, qword ptr [\reg + \off + 16]
    mov rax, qword ptr [\reg + \off]
.endm

# where-predicate record (c_wp_init / c_wp_test), on the caller's stack
.equ WP_KIND, 0                     /* 0 a callable, 1 key/operator/value */
.equ WP_OP,   8                     /* OP_* */
.equ WP_KEY,  16                    /* slot: the callable, or the key */
.equ WP_VAL,  40                    /* slot */
.equ WP_SIZE, 64
.equ OP_EQ, 0
.equ OP_NE, 1
.equ OP_LT, 2
.equ OP_GT, 3
.equ OP_LE, 4
.equ OP_GE, 5
.equ OP_ID, 6
.equ OP_NID, 7
.equ OP_CMP, 8

SECTION_CSTRING
l_c_empty:  .byte 0
l_c_bad:    .asciz "BadMethodCallException"
l_c_badm1:  .asciz "Method Illuminate\\Support\\Collection::"
l_c_badm2:  .asciz " does not exist."
l_c_exc:    .asciz "Exception"
l_c_prop1:  .asciz "Property ["
l_c_prop2:  .asciz "] does not exist on this collection instance."
l_c_inf:    .asciz "Illuminate\\Support\\ItemNotFoundException"
l_c_inval:  .asciz "InvalidArgumentException"
l_c_valerr: .asciz "ValueError"
l_c_range:  .asciz "range"

SECTION_TEXT

# ===========================================================================
#  Core helpers (SysV ABI: rbx, rbp, r12-r15 preserved)
# ===========================================================================

# ARR* c_new(cap) — an empty collection
c_new:
    sub rsp, 8
    call _core_arr_new
    or qword ptr [rax + ARR_FLAGS], ARRF_COLL
    add rsp, 8
    ret

# ARR* c_plain(src) — a plain array copy of src (no object flags)
c_plain:
    sub rsp, 8
    call _core_arr_clone
    and qword ptr [rax + ARR_FLAGS], 4  # only Value's ARRF_HASINT stays
    add rsp, 8
    ret

# ARR* c_copy(src) — a collection holding a copy of src's entries
c_copy:
    sub rsp, 8
    call _core_arr_clone
    mov rcx, qword ptr [rax + ARR_FLAGS]
    and rcx, 4                          # Value's ARRF_HASINT
    or rcx, ARRF_COLL
    mov qword ptr [rax + ARR_FLAGS], rcx
    add rsp, 8
    ret

# void c_store(slot, t, a, b) — leaf; store a copy (undefined -> null; an
# array loses its owner: copy-on-write)
c_store:
    cmp rsi, V_UNDEF
    jne 1f
    mov esi, V_NULL
    xor edx, edx
    xor ecx, ecx
1:  mov qword ptr [rdi], rsi
    mov qword ptr [rdi + 8], rdx
    mov qword ptr [rdi + 16], rcx
    cmp rsi, V_ARRAY
    jne 2f
    mov qword ptr [rdx + ARR_OWNER], 0
2:  ret

# void c_push(arr, t, a, b) — $arr[] = value
c_push:
    sub rsp, 40
    mov qword ptr [rsp], rsi
    mov qword ptr [rsp + 8], rdx
    mov qword ptr [rsp + 16], rcx
    call _core_arr_push
    mov rdi, rax
    mov rsi, qword ptr [rsp]
    mov rdx, qword ptr [rsp + 8]
    mov rcx, qword ptr [rsp + 16]
    call c_store
    add rsp, 40
    ret

# void c_set(arr, kt, ka, kb, t, a, b=r10) — $arr[key] = value (key normalised)
c_set:
    sub rsp, 40
    mov qword ptr [rsp], r8
    mov qword ptr [rsp + 8], r9
    mov qword ptr [rsp + 16], r10
    call _core_arr_slot
    mov rdi, rax
    mov rsi, qword ptr [rsp]
    mov rdx, qword ptr [rsp + 8]
    mov rcx, qword ptr [rsp + 16]
    call c_store
    add rsp, 40
    ret

# void c_put_ent(arr, ent, keep) — copy an entry: its key is kept when it
# is a string or keep != 0, else the value is appended
c_put_ent:
    cmp qword ptr [rsi + ENT_KEY], V_INT
    jne 1f
    test rdx, rdx
    jnz 1f
    mov rdx, qword ptr [rsi + ENT_VAL + 8]
    mov rcx, qword ptr [rsi + ENT_VAL + 16]
    mov rsi, qword ptr [rsi + ENT_VAL]
    jmp c_push
1:  mov rax, rsi
    mov rsi, qword ptr [rax + ENT_KEY]
    mov rdx, qword ptr [rax + ENT_KEY + 8]
    mov rcx, qword ptr [rax + ENT_KEY + 16]
    mov r8, qword ptr [rax + ENT_VAL]
    mov r9, qword ptr [rax + ENT_VAL + 8]
    mov r10, qword ptr [rax + ENT_VAL + 16]
    jmp c_set

# void c_push_slot(arr, slot) / c_set_slot(arr, kslot, vslot)
c_push_slot:
    mov rax, rsi
    mov rsi, qword ptr [rax]
    mov rdx, qword ptr [rax + 8]
    mov rcx, qword ptr [rax + 16]
    jmp c_push
c_set_slot:
    mov rax, rsi
    mov r11, rdx
    mov rsi, qword ptr [rax]
    mov rdx, qword ptr [rax + 8]
    mov rcx, qword ptr [rax + 16]
    mov r8, qword ptr [r11]
    mov r9, qword ptr [r11 + 8]
    mov r10, qword ptr [r11 + 16]
    jmp c_set

# void c_remove(arr, i) — leaf; drop entry i (later entries move down;
# ARR_NEXT is kept, as PHP's unset)
c_remove:
    mov rax, qword ptr [rdi + ARR_COUNT]
    cmp rsi, rax
    jae 9f
    dec rax
    mov qword ptr [rdi + ARR_COUNT], rax
    imul r8, rsi, ENT_SIZE
    add r8, qword ptr [rdi + ARR_ENTRIES]   # dst
    sub rax, rsi
    imul rax, rax, ENT_SIZE                 # bytes to move
1:  test rax, rax
    jz 9f
    mov r9, qword ptr [r8 + ENT_SIZE]
    mov r10, qword ptr [r8 + ENT_SIZE + 8]
    mov qword ptr [r8], r9
    mov qword ptr [r8 + 8], r10
    add r8, 16
    sub rax, 16
    jmp 1b
9:  ret

# i c_index(arr, kt, ka, kb) — the entry index of a key, or -1
c_index:
    push rbx
    mov rbx, rdi
    call _core_arr_find
    test rax, rax
    jz 8f
    sub rax, qword ptr [rbx + ARR_ENTRIES]
    sub rax, ENT_VAL
    xor edx, edx
    mov ecx, ENT_SIZE
    div rcx
    jmp 9f
8:  mov rax, -1
9:  pop rbx
    ret

# void c_assign(dst, src) — leaf; dst takes over src's entries (in place:
# the collection object keeps its identity)
c_assign:
    mov rax, qword ptr [rsi + ARR_COUNT]
    mov qword ptr [rdi + ARR_COUNT], rax
    mov rax, qword ptr [rsi + ARR_COUNT + 8]
    mov qword ptr [rdi + ARR_COUNT + 8], rax
    mov rax, qword ptr [rsi + ARR_NEXT]
    mov qword ptr [rdi + ARR_NEXT], rax
    mov rax, qword ptr [rsi + ARR_NEXT + 8]
    mov qword ptr [rdi + ARR_NEXT + 8], rax
    mov rax, qword ptr [rsi + ARR_INDEX]    # V1: the key index goes with them
    mov qword ptr [rdi + ARR_INDEX], rax
    mov rax, qword ptr [rsi + ARR_FLAGS]    # and Value's ARRF_HASINT
    and rax, 4
    mov rcx, qword ptr [rdi + ARR_FLAGS]
    and rcx, -5
    or rcx, rax
    mov qword ptr [rdi + ARR_FLAGS], rcx
    ret

# bool c_is_cb(slot) — leaf; useAsCallable: a closure (strings never)
c_is_cb:
    xor eax, eax
    cmp qword ptr [rdi], V_OBJECT
    jne 1f
    cmp qword ptr [rdi + 8], OBJ_CLOSURE
    sete al
1:  ret

# bool c_is_coll(t, a) — leaf
c_is_coll:
    xor eax, eax
    cmp rdi, V_ARRAY
    jne 1f
    mov rax, qword ptr [rsi + ARR_FLAGS]
    shr rax, 1
    and eax, 1
1:  ret

# bool c_is_obj(t, a) — leaf; is_object()
c_is_obj:
    cmp rdi, V_ARRAY
    jne 1f
    xor eax, eax
    test qword ptr [rsi + ARR_FLAGS], ARRF_OBJMASK
    setne al
    ret
1:  lea rcx, [rdi - V_HTML]             # HtmlString, tables, rows, builtin objects
    xor eax, eax
    cmp rcx, (V_OBJECT - V_HTML)
    setbe al
    ret

# ARR* c_arrayable(t, a, b) — getArrayableItems() as a read-only view:
# arrays and collections themselves, null -> [], scalars -> [v], stdClass ->
# its properties, other objects -> []
c_arrayable:
    ENTER
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    cmp rdi, V_ARRAY
    jne 1f
    mov rax, rsi
    LEAVE
1:  mov edi, 1
    call _core_arr_new
    mov r14, rax
    cmp rbx, V_NULL
    jle 9f
    cmp rbx, V_FLOAT
    je 2f
    cmp rbx, V_STR
    ja 9f                               # objects
2:  mov rdi, r14
    mov rsi, rbx
    mov rdx, r12
    mov rcx, r13
    call c_push
9:  mov rax, r14
    LEAVE

# ARR* c_own(t, a, b) — getArrayableItems() as a new collection
c_own:
    sub rsp, 8
    call c_arrayable
    mov rdi, rax
    call c_copy
    add rsp, 8
    ret

# (t,a,b) c_value(slot) — value($default): a closure is called
c_value:
    push rbx
    mov rbx, rdi
    call c_is_cb
    test rax, rax
    jz 1f
    mov rdi, rbx
    xor esi, esi
    call c_calls
    jmp 9f
1:  mov rax, qword ptr [rbx]
    mov rdx, qword ptr [rbx + 8]
    mov rcx, qword ptr [rbx + 16]
    cmp rax, V_UNDEF
    jne 9f
    mov eax, V_NULL
9:  pop rbx
    ret

# ===========================================================================
#  Callbacks
# ===========================================================================

# (t,a,b) c_calls(cb_slot, n, s1, s2, s3) — call a callable with the values
# of n (<= 3) slots
c_calls:
    sub rsp, 88                         # args at [rsp + 8 .. 80)
    cmp rsi, 1
    jb 1f
    mov rax, qword ptr [rdx]
    mov r9, qword ptr [rdx + 8]
    mov r10, qword ptr [rdx + 16]
    mov qword ptr [rsp + 8], rax
    mov qword ptr [rsp + 16], r9
    mov qword ptr [rsp + 24], r10
    cmp rsi, 2
    jb 1f
    mov rax, qword ptr [rcx]
    mov r9, qword ptr [rcx + 8]
    mov r10, qword ptr [rcx + 16]
    mov qword ptr [rsp + 32], rax
    mov qword ptr [rsp + 40], r9
    mov qword ptr [rsp + 48], r10
    cmp rsi, 3
    jb 1f
    mov rax, qword ptr [r8]
    mov r9, qword ptr [r8 + 8]
    mov r10, qword ptr [r8 + 16]
    mov qword ptr [rsp + 56], rax
    mov qword ptr [rsp + 64], r9
    mov qword ptr [rsp + 72], r10
1:  mov r8, rsi
    lea rcx, [rsp + 8]
    mov rax, rdi
    mov rdi, qword ptr [rax]
    mov rsi, qword ptr [rax + 8]
    mov rdx, qword ptr [rax + 16]
    call _core_val_call
    add rsp, 88
    ret

# (t,a,b) c_callvk(cb_slot, ent) — $cb($value, $key)
c_callvk:
    lea rdx, [rsi + ENT_VAL]
    lea rcx, [rsi + ENT_KEY]
    mov esi, 2
    jmp c_calls

# (t,a,b) c_callv(cb_slot, slot) — $cb($value)
c_callv:
    mov rdx, rsi
    mov esi, 1
    jmp c_calls

# (t,a,b) c_callself(cb_slot, ARR* self, extra_slot | 0) — $cb($this[, extra])
c_callself:
    sub rsp, 40
    mov qword ptr [rsp], V_ARRAY
    mov qword ptr [rsp + 8], rsi
    mov qword ptr [rsp + 16], 0
    mov rcx, rdx
    mov rdx, rsp
    mov esi, 1
    test rcx, rcx
    jz 1f
    mov esi, 2
1:  call c_calls
    add rsp, 40
    ret

# bool c_truthy_call(cb_slot, ent)
c_truthy_call:
    sub rsp, 8
    call c_callvk
    mov rdi, rax
    mov rsi, rdx
    mov rdx, rcx
    call _core_val_truthy
    add rsp, 8
    ret

# ===========================================================================
#  data_get, valueRetriever, operatorForWhere
# ===========================================================================

# (t,a,b) c_seg(t,a,b, kt,ka,kb) — one data_get step: arrays and
# collections by key (array_key_exists), stdClass by isset(), rows by
# column; V_UNDEF when missing
c_seg:
    push rbx
    cmp rdi, V_ARRAY
    jne 5f
    mov rbx, qword ptr [rsi + ARR_FLAGS]
    mov rdi, rsi
    mov rsi, rcx
    mov rdx, r8
    mov rcx, r9
    call _core_arr_find
    test rax, rax
    jz 8f
    mov rdx, qword ptr [rax + 8]
    mov rcx, qword ptr [rax + 16]
    mov rax, qword ptr [rax]
    test rbx, ARRF_OBJECT               # stdClass: isset() — null is missing
    jz 9f
    cmp rax, V_NULL
    jle 8f
    jmp 9f
5:  cmp rdi, V_ROW
    jne 8f
    call _core_val_index
    jmp 9f
8:  mov rax, V_UNDEF
    xor edx, edx
    xor ecx, ecx
9:  pop rbx
    ret

# (t,a,b) c_data_get(target_slot, key_slot) — data_get($target, $key)
# without a default: V_UNDEF when missing. A null key is the target; other
# keys are split at '.' (no wildcards).
#   r14, r15, S24 the current target  S25 segment start  S26 end of the key
#   S27 segment end
c_data_get:
    ENTER SLOTS
    mov r14, qword ptr [rdi]
    mov r15, qword ptr [rdi + 8]
    mov rax, qword ptr [rdi + 16]
    mov qword ptr [rbp + S24], rax
    mov rax, qword ptr [rsi]
    mov rdx, qword ptr [rsi + 8]
    mov rcx, qword ptr [rsi + 16]
    cmp rax, V_NULL
    jle 8f
    cmp rax, V_INT
    jne 1f
    mov rdi, r14
    mov rsi, r15
    mov r9, rcx
    mov r8, rdx
    mov rcx, rax
    mov rdx, qword ptr [rbp + S24]
    call c_seg
    LEAVE
1:  mov rdi, rax
    mov rsi, rdx
    mov rdx, rcx
    call _core_val_to_str
    mov qword ptr [rbp + S25], rax
    add rax, rdx
    mov qword ptr [rbp + S26], rax
2:  mov rax, qword ptr [rbp + S25]  # the segment: S25 .. S27
3:  cmp rax, qword ptr [rbp + S26]
    jae 4f
    cmp byte ptr [rax], 46
    je 4f
    inc rax
    jmp 3b
4:  mov qword ptr [rbp + S27], rax
    mov rdi, r14
    mov rsi, r15
    mov rdx, qword ptr [rbp + S24]
    mov ecx, V_STR
    mov r8, qword ptr [rbp + S25]
    mov r9, rax
    sub r9, r8
    call c_seg
    mov r14, rax
    mov r15, rdx
    mov qword ptr [rbp + S24], rcx
    cmp rax, V_UNDEF
    je 8f
    mov rax, qword ptr [rbp + S27]
    cmp rax, qword ptr [rbp + S26]
    jae 8f
    inc rax
    mov qword ptr [rbp + S25], rax
    jmp 2b
8:  mov rax, r14
    mov rdx, r15
    mov rcx, qword ptr [rbp + S24]
    LEAVE

# (t,a,b) c_retr(key_slot, ent, with_key) — valueRetriever($key)($value[,
# $key]): a closure is called, anything else is a data_get path (missing ->
# null)
c_retr:
    sub rsp, 40
    mov qword ptr [rsp], rdi
    mov qword ptr [rsp + 8], rsi
    mov qword ptr [rsp + 16], rdx
    call c_is_cb
    test rax, rax
    jz 2f
    mov rdi, qword ptr [rsp]
    mov rsi, qword ptr [rsp + 8]
    cmp qword ptr [rsp + 16], 0
    je 1f
    call c_callvk
    jmp 9f
1:  add rsi, ENT_VAL
    call c_callv
    jmp 9f
2:  mov rdi, qword ptr [rsp + 8]
    add rdi, ENT_VAL
    mov rsi, qword ptr [rsp]
    call c_data_get
    cmp rax, V_UNDEF
    jne 9f
    mov eax, V_NULL
    xor edx, edx
    xor ecx, ecx
9:  add rsp, 40
    ret

# op c_opcode(t, a, b) — an operator string's OP_* (anything else: OP_EQ,
# switch's default)
c_opcode:
    ENTER
    mov r14d, OP_EQ
    cmp rdi, V_STR
    jne 9f
    mov rbx, rsi
    mov r12, rdx
    LA r13, l_c_ops
1:  mov rdi, qword ptr [r13]
    test rdi, rdi
    jz 9f
    mov rsi, rbx
    mov rdx, r12
    call c_slice_is
    test rax, rax
    jnz 2f
    add r13, 16
    jmp 1b
2:  mov r14, qword ptr [r13 + 8]
9:  mov rax, r14
    LEAVE

# bool c_slice_is(cstr, ptr, len) — leaf; exact equality
c_slice_is:
1:  movzx r8d, byte ptr [rdi]
    inc rdi
    test r8d, r8d
    jz 3f
    test rdx, rdx
    jz 4f
    movzx r9d, byte ptr [rsi]
    inc rsi
    cmp r8d, r9d
    jne 4f
    dec rdx
    jmp 1b
3:  xor eax, eax
    test rdx, rdx
    sete al
    ret
4:  xor eax, eax
    ret

# void c_wp_init(wp, argv, argc) — operatorForWhere(...func_get_args()):
# a closure is used as is; else ($key) -> = true, ($key, $value) -> = $value,
# ($key, $op, $value)
c_wp_init:
    ENTER
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    xor eax, eax
    mov qword ptr [rbx + WP_KEY], rax   # null key, null value
    mov qword ptr [rbx + WP_KEY + 8], rax
    mov qword ptr [rbx + WP_KEY + 16], rax
    mov qword ptr [rbx + WP_VAL], rax
    mov qword ptr [rbx + WP_VAL + 8], rax
    mov qword ptr [rbx + WP_VAL + 16], rax
    mov qword ptr [rbx + WP_OP], rax
    test r13, r13
    jz 5f
    mov rax, qword ptr [r12]
    mov rcx, qword ptr [r12 + 8]
    mov rdx, qword ptr [r12 + 16]
    mov qword ptr [rbx + WP_KEY], rax
    mov qword ptr [rbx + WP_KEY + 8], rcx
    mov qword ptr [rbx + WP_KEY + 16], rdx
    mov rdi, r12
    call c_is_cb
    test rax, rax
    jz 5f
    mov qword ptr [rbx + WP_KIND], 0
    LEAVE
5:  mov qword ptr [rbx + WP_KIND], 1
    cmp r13, 2
    jae 6f
    mov qword ptr [rbx + WP_VAL], V_BOOL    # where($key): = true
    mov qword ptr [rbx + WP_VAL + 8], 1
    LEAVE
6:  jne 7f
    mov rax, qword ptr [r12 + SLOT_SIZE]    # where($key, $value)
    mov rcx, qword ptr [r12 + SLOT_SIZE + 8]
    mov rdx, qword ptr [r12 + SLOT_SIZE + 16]
    mov qword ptr [rbx + WP_VAL], rax
    mov qword ptr [rbx + WP_VAL + 8], rcx
    mov qword ptr [rbx + WP_VAL + 16], rdx
    LEAVE
7:  mov rdi, qword ptr [r12 + SLOT_SIZE]    # where($key, $op, $value)
    mov rsi, qword ptr [r12 + SLOT_SIZE + 8]
    mov rdx, qword ptr [r12 + SLOT_SIZE + 16]
    call c_opcode
    mov qword ptr [rbx + WP_OP], rax
    mov rax, qword ptr [r12 + (2 * SLOT_SIZE)]
    mov rcx, qword ptr [r12 + (2 * SLOT_SIZE + 8)]
    mov rdx, qword ptr [r12 + (2 * SLOT_SIZE + 16)]
    mov qword ptr [rbx + WP_VAL], rax
    mov qword ptr [rbx + WP_VAL + 8], rcx
    mov qword ptr [rbx + WP_VAL + 16], rdx
    LEAVE

# bool c_wp_test(wp, ent) — the predicate on one entry
#   r14, r15, S24 retrieved  S25..S27 value  S28 scratch
c_wp_test:
    ENTER SLOTS
    mov rbx, rdi
    mov r12, rsi
    cmp qword ptr [rbx + WP_KIND], 0
    jne 1f
    lea rdi, [rbx + WP_KEY]
    call c_truthy_call
    LEAVE
1:  lea rdi, [r12 + ENT_VAL]
    lea rsi, [rbx + WP_KEY]
    call c_data_get
    cmp rax, V_UNDEF
    jne 2f
    mov eax, V_NULL
    xor edx, edx
    xor ecx, ecx
2:  mov r14, rax
    mov r15, rdx
    mov qword ptr [rbp + S24], rcx
    mov rax, qword ptr [rbx + WP_VAL]
    cmp rax, V_UNDEF
    jne 3f
    mov eax, V_NULL
3:  mov qword ptr [rbp + S25], rax
    mov rax, qword ptr [rbx + WP_VAL + 8]
    mov qword ptr [rbp + S26], rax
    mov rax, qword ptr [rbx + WP_VAL + 16]
    mov qword ptr [rbp + S27], rax
    xor ecx, ecx                        # strings: is_string or Stringable
    cmp r14, V_STR
    je 31f
    cmp r14, V_HTML
    jne 32f
31: inc ecx
32: mov rax, qword ptr [rbp + S25]
    cmp rax, V_STR
    je 33f
    cmp rax, V_HTML
    jne 34f
33: inc ecx
34: cmp ecx, 2
    jae 4f
    mov rdi, r14                        # exactly one object: only != matches
    mov rsi, r15
    call c_is_obj
    mov qword ptr [rbp + S28], rax
    mov rdi, qword ptr [rbp + S25]
    mov rsi, qword ptr [rbp + S26]
    call c_is_obj
    add rax, qword ptr [rbp + S28]
    cmp rax, 1
    jne 4f
    mov rcx, qword ptr [rbx + WP_OP]
    xor eax, eax
    cmp rcx, OP_NE
    je 35f
    cmp rcx, OP_NID
    jne 36f
35: mov eax, 1
36: LEAVE
4:  mov rax, qword ptr [rbx + WP_OP]
    cmp rax, OP_NE
    je 41f
    cmp rax, OP_LT
    je 42f
    cmp rax, OP_GT
    je 43f
    cmp rax, OP_LE
    je 44f
    cmp rax, OP_GE
    je 45f
    cmp rax, OP_ID
    je 46f
    cmp rax, OP_NID
    je 47f
    cmp rax, OP_CMP
    je 48f
    call c_wp_ab                        # = and ==
    call _core_val_loose_eq
    LEAVE
41: call c_wp_ab
    call _core_val_loose_eq
    xor eax, 1
    LEAVE
42: call c_wp_ab                        # r < v
    call _core_val_compare
    cmp eax, 0
    setl al
    movzx eax, al
    LEAVE
43: call c_wp_ba                        # r > v is v < r
    call _core_val_compare
    cmp eax, 0
    setl al
    movzx eax, al
    LEAVE
44: call c_wp_ab
    call _core_val_compare
    cmp eax, 0
    setle al
    movzx eax, al
    LEAVE
45: call c_wp_ba
    call _core_val_compare
    cmp eax, 0
    setle al
    movzx eax, al
    LEAVE
46: call c_wp_ab
    call _core_val_strict_eq
    LEAVE
47: call c_wp_ab
    call _core_val_strict_eq
    xor eax, 1
    LEAVE
48: call c_wp_ab
    call _core_val_compare
    cmp eax, 0
    setne al
    movzx eax, al
    LEAVE

# leaf helpers of c_wp_test (its frame: rbp): (rdi..r9) = (retrieved, value)
# / (value, retrieved)
c_wp_ab:
    mov rdi, r14
    mov rsi, r15
    mov rdx, qword ptr [rbp + S24]
    mov rcx, qword ptr [rbp + S25]
    mov r8, qword ptr [rbp + S26]
    mov r9, qword ptr [rbp + S27]
    ret
c_wp_ba:
    mov rdi, qword ptr [rbp + S25]
    mov rsi, qword ptr [rbp + S26]
    mov rdx, qword ptr [rbp + S27]
    mov rcx, r14
    mov r8, r15
    mov r9, qword ptr [rbp + S24]
    ret

# bool c_in(t,a,b, ARR*, strict) — in_array()
#   rbx, r12, r13 needle  r14 array  r15 strict  S24 index
c_in:
    ENTER SLOTS
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    mov qword ptr [rbp + S24], 0
1:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [r14 + ARR_COUNT]
    jae 8f
    ENTP r10, r14, rax
    inc qword ptr [rbp + S24]
    mov rcx, qword ptr [r10 + ENT_VAL]
    mov r8, qword ptr [r10 + ENT_VAL + 8]
    mov r9, qword ptr [r10 + ENT_VAL + 16]
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    test r15, r15
    jz 2f
    call _core_val_strict_eq
    jmp 3f
2:  call _core_val_loose_eq
3:  test rax, rax
    jz 1b
    mov eax, 1
    LEAVE
8:  xor eax, eax
    LEAVE

SECTION_CONST
.p2align 3
l_c_ops:
    .quad l_op_eq, OP_EQ
    .quad l_op_eq2, OP_EQ
    .quad l_op_ne, OP_NE
    .quad l_op_ne2, OP_NE
    .quad l_op_lt, OP_LT
    .quad l_op_gt, OP_GT
    .quad l_op_le, OP_LE
    .quad l_op_ge, OP_GE
    .quad l_op_id, OP_ID
    .quad l_op_nid, OP_NID
    .quad l_op_cmp, OP_CMP
    .quad 0, 0
SECTION_CSTRING
l_op_eq:  .asciz "="
l_op_eq2: .asciz "=="
l_op_ne:  .asciz "!="
l_op_ne2: .asciz "<>"
l_op_lt:  .asciz "<"
l_op_gt:  .asciz ">"
l_op_le:  .asciz "<="
l_op_ge:  .asciz ">="
l_op_id:  .asciz "==="
l_op_nid: .asciz "!=="
l_op_cmp: .asciz "<=>"
SECTION_TEXT

# ===========================================================================
#  Sorting (stable, as PHP 8's sort functions)
# ===========================================================================

.equ S29, -88                       /* c_sort: mid */
.equ S30, -96                       /*         hi  */

# ENT** c_sort(arr, cmp, ctx) — the addresses of arr's entries, sorted
# stably (bottom-up merge sort) by cmp(ctx, entA, entB): > 0 puts B first
#   r12 cmp  r13 ctx  r14 n  r15 runs  S24 the other buffer  S25 width
#   S26 run start  rbx left  S27 right  S28 out   S29 mid, S30 hi
c_sort:
    ENTER 64
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, qword ptr [rbx + ARR_COUNT]
    lea rdi, [r14 * 8 + 8]
    call c_alloc
    mov r15, rax
    lea rdi, [r14 * 8 + 8]
    call c_alloc
    mov qword ptr [rbp + S24], rax
    mov r9, qword ptr [rbx + ARR_ENTRIES]
    xor r10d, r10d
1:  cmp r10, r14
    jae 2f
    imul r11, r10, ENT_SIZE
    add r11, r9
    mov qword ptr [r15 + r10 * 8], r11
    inc r10
    jmp 1b
2:  mov qword ptr [rbp + S25], 1
3:  cmp qword ptr [rbp + S25], r14
    jae 90f
    mov qword ptr [rbp + S26], 0
4:  mov rax, qword ptr [rbp + S26]
    cmp rax, r14
    jae 8f
    mov rcx, qword ptr [rbp + S25]
    lea r9, [rax + rcx]
    cmp r9, r14
    cmova r9, r14
    lea r10, [rax + rcx * 2]
    cmp r10, r14
    cmova r10, r14
    mov qword ptr [rbp + S29], r9
    mov qword ptr [rbp + S30], r10
    mov rbx, rax
    mov qword ptr [rbp + S27], r9
    mov qword ptr [rbp + S28], rax
5:  cmp rbx, qword ptr [rbp + S29]
    jae 6f                              # left run used up
    mov rax, qword ptr [rbp + S27]
    cmp rax, qword ptr [rbp + S30]
    jae 7f                              # right run used up
    mov rdi, r13
    mov rsi, qword ptr [r15 + rbx * 8]
    mov rdx, qword ptr [r15 + rax * 8]
    call r12
    cmp rax, 0
    jg 6f
7:  cmp rbx, qword ptr [rbp + S29]
    jae 79f
    mov r11, qword ptr [r15 + rbx * 8]
    mov rcx, qword ptr [rbp + S24]
    mov rax, qword ptr [rbp + S28]
    mov qword ptr [rcx + rax * 8], r11
    inc rbx
    inc qword ptr [rbp + S28]
    jmp 5b
6:  mov rax, qword ptr [rbp + S27]
    cmp rax, qword ptr [rbp + S30]
    jae 79f
    mov r11, qword ptr [r15 + rax * 8]
    mov rcx, qword ptr [rbp + S24]
    mov rdx, qword ptr [rbp + S28]
    mov qword ptr [rcx + rdx * 8], r11
    inc qword ptr [rbp + S27]
    inc qword ptr [rbp + S28]
    jmp 5b
79: mov rax, qword ptr [rbp + S30]
    mov qword ptr [rbp + S26], rax
    jmp 4b
8:  mov rax, r15
    mov r15, qword ptr [rbp + S24]
    mov qword ptr [rbp + S24], rax
    shl qword ptr [rbp + S25], 1
    jmp 3b
90: mov rax, r15
    LEAVE

# ptr c_alloc(n) — arena memory (never 0: the error is set instead and a
# scratch buffer returned, as val_alloc)
c_alloc:
    sub rsp, 8
    call _core_arena_alloc
    test rax, rax
    jnz 9f
    LSTR rdi, "Out of memory"
    call _core_val_set_error
    TLA rax, T_val_trash
9:  add rsp, 8
    ret

# comparators: (ctx, entA, entB) -> int
# values (ctx 1: descending, as arsort: ties keep their order)
c_cmp_val:
    push rbx
    mov rbx, rdi
    mov rax, rsi
    mov r11, rdx
    mov rdi, qword ptr [rax + ENT_VAL]
    mov rsi, qword ptr [rax + ENT_VAL + 8]
    mov rdx, qword ptr [rax + ENT_VAL + 16]
    mov rcx, qword ptr [r11 + ENT_VAL]
    mov r8, qword ptr [r11 + ENT_VAL + 8]
    mov r9, qword ptr [r11 + ENT_VAL + 16]
    jmp 1f
# keys (ctx 1: descending)
c_cmp_key:
    push rbx
    mov rbx, rdi
    mov rax, rsi
    mov r11, rdx
    mov rdi, qword ptr [rax + ENT_KEY]
    mov rsi, qword ptr [rax + ENT_KEY + 8]
    mov rdx, qword ptr [rax + ENT_KEY + 16]
    mov rcx, qword ptr [r11 + ENT_KEY]
    mov r8, qword ptr [r11 + ENT_KEY + 8]
    mov r9, qword ptr [r11 + ENT_KEY + 16]
1:  call _core_val_compare
    movsxd rax, eax
    test rbx, rbx
    jz 2f
    neg rax
2:  pop rbx
    ret

# a user comparator (ctx = its slot): (int) $cb($a, $b)
c_cmp_user:
    sub rsp, 8
    lea rcx, [rdx + ENT_VAL]
    lea rdx, [rsi + ENT_VAL]
    mov esi, 2
    call c_calls
    mov rdi, rax
    mov rsi, rdx
    mov rdx, rcx
    call _core_val_to_int
    add rsp, 8
    ret

# ARR* c_from_ptrs(ptrs, n) — a collection of the entries, keys kept
c_from_ptrs:
    ENTER
    mov rbx, rdi
    mov r12, rsi
    mov rdi, rsi
    call c_new
    mov r13, rax
    xor r14d, r14d
1:  cmp r14, r12
    jae 9f
    mov rsi, qword ptr [rbx + r14 * 8]
    mov rdi, r13
    mov edx, 1
    call c_put_ent
    inc r14
    jmp 1b
9:  mov rax, r13
    LEAVE

# ARR* c_sorted(arr, cmp, ctx) — a collection of arr's entries in sorted order
c_sorted:
    push rbx
    mov rbx, rdi
    call c_sort
    mov rdi, rax
    mov rsi, qword ptr [rbx + ARR_COUNT]
    call c_from_ptrs
    pop rbx
    ret

# ===========================================================================
#  Entry points
# ===========================================================================

# (t,a,b) _collections_method(recv_slot, name_ptr, name_len, argv, argc)
FN _collections_method
    ENTER SLOTS
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    LA rax, l_c_methods
    mov qword ptr [rbp + S24], rax
1:  mov rax, qword ptr [rbp + S24]
    mov rdx, qword ptr [rax]
    test rdx, rdx
    jz 8f
    mov rdi, r12
    mov rsi, r13
    call c_ieq
    test rax, rax
    jnz 2f
    add qword ptr [rbp + S24], 16
    jmp 1b
2:  mov rax, qword ptr [rbp + S24]
    mov rdi, rbx
    mov rsi, r14
    mov rdx, r15
    call qword ptr [rax + 8]
    LEAVE
8:  LA rdi, l_c_badm1               # BadMethodCallException
    mov rsi, r12
    mov rdx, r13
    LA rcx, l_c_badm2
    call c_msg
    mov rsi, rax
    LA rdi, l_c_bad
    call _core_val_throw
    RET_NULL

# (t,a,b) _collections_prop(t,a,b, name_ptr, name_len) — Collection::__get: the
# higher-order proxies are not provided, so every property throws
FN _collections_prop
    ENTER
    LA rdi, l_c_prop1
    mov rsi, rcx
    mov rdx, r8
    LA rcx, l_c_prop2
    call c_msg
    mov rsi, rax
    LA rdi, l_c_exc
    call _core_val_throw
    RET_NULL

# (ptr, len) _collections_to_str(t,a,b) — __toString: toJson()
FN _collections_to_str
    jmp _core_val_json

# (t,a,b) _collections_construct(argv, argc) — new Collection($items = [])
FN _collections_construct
    ENTER
    test rsi, rsi
    jz 1f
    mov rax, rdi
    mov rdi, qword ptr [rax]
    mov rsi, qword ptr [rax + 8]
    mov rdx, qword ptr [rax + 16]
    call c_own
    RET_ARR rax
1:  xor edi, edi
    call c_new
    RET_ARR rax

FN _collections_fn_collect
    jmp _collections_construct
FN _collections_fn_make
    jmp _collections_construct

FN _collections_fn_empty
    ENTER
    xor edi, edi
    call c_new
    RET_ARR rax

# Collection::wrap($value): a collection's items, an array, [] for null,
# else [$value]
#   r14 argv  r15 argc  r12, r13, S24 the value
FN _collections_fn_wrap
    ENTER SLOTS
    mov r14, rdi
    mov r15, rsi
    xor edi, edi
    call c_new
    mov rbx, rax
    test r15, r15
    jz 9f
    mov r12, qword ptr [r14]
    mov r13, qword ptr [r14 + 8]
    mov rax, qword ptr [r14 + 16]
    mov qword ptr [rbp + S24], rax
    cmp r12, V_NULL
    jle 9f
    cmp r12, V_ARRAY
    jne 2f
    test qword ptr [r13 + ARR_FLAGS], ARRF_OBJECT
    jnz 2f                              # stdClass: not an array
    mov rdi, r13
    call c_copy
    RET_ARR rax
2:  mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    mov rcx, qword ptr [rbp + S24]
    call c_push
9:  RET_ARR rbx

# Collection::range($from, $to, $step = 1) — range()
FN _collections_fn_range
    ENTER
    mov rdx, rdi                    # range() (Lang), through the helpers
    mov rcx, rsi
    LSTR rdi, "range"
    mov esi, 5
    call _core_call_function
    cmp rax, V_ARRAY
    jne 9f
    or qword ptr [rdx + ARR_FLAGS], ARRF_COLL
9:  LEAVE

# Collection::times($number, $callback = null) — 1..n, mapped by the
# callback ($number, $index)
#   rbx argv  r12 argc  r13 the collection  r14 n  r15 i
FN _collections_fn_times
    ENTER
    mov rbx, rdi
    mov r12, rsi
    xor edi, edi
    call c_new
    mov r13, rax
    test r12, r12
    jz 9f
    mov rdi, qword ptr [rbx]
    mov rsi, qword ptr [rbx + 8]
    mov rdx, qword ptr [rbx + 16]
    call _core_val_to_int
    mov r14, rax
    mov r15d, 1
1:  cmp r15, r14
    jg 9f
    mov rdi, r13
    mov esi, V_INT
    mov rdx, r15
    xor ecx, ecx
    call c_push
    inc r15
    jmp 1b
9:  cmp r12, 2
    jb 10f
    cmp qword ptr [rbx + SLOT_SIZE], V_NULL
    jle 10f
    mov rdi, r13                        # ->map($callback)
    lea rsi, [rbx + SLOT_SIZE]
    call c_map
    mov r13, rax
10: RET_ARR r13

# cstr c_msg(cstr1, ptr, len, cstr2) — cstr1 . slice . cstr2 in the arena
c_msg:
    ENTER SLOTS
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    call _core_str_len
    mov r15, rax
    mov rdi, r14
    call _core_str_len
    add rax, r15
    add rax, r13
    lea rdi, [rax + 1]
    call c_alloc
    mov qword ptr [rbp + S24], rax
    mov rdi, rax
    mov rsi, rbx
    call _core_buf_cstr
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    call _core_mem_copy
    mov rdi, rax
    mov rsi, r14
    call _core_buf_cstr
    mov byte ptr [rax], 0
    mov rax, qword ptr [rbp + S24]
    LEAVE

# bool c_ieq(ptr, len, lower_cstr) — leaf; ASCII case-insensitive
c_ieq:
1:  movzx r8d, byte ptr [rdx]
    inc rdx
    test r8d, r8d
    jz 3f
    test rsi, rsi
    jz 4f
    movzx r9d, byte ptr [rdi]
    inc rdi
    lea r10d, [r9 - 65]
    cmp r10d, 25
    ja 2f
    add r9d, 32
2:  cmp r9d, r8d
    jne 4f
    dec rsi
    jmp 1b
3:  xor eax, eax
    test rsi, rsi
    sete al
    ret
4:  xor eax, eax
    ret

# ===========================================================================
#  Generic loops
# ===========================================================================

# ARR* c_map(arr, cb_slot) — Arr::map: keys kept, $cb($value, $key) (a
# function named by a string gets only the value: Laravel retries
# array_map with one array after the ArgumentCountError)
#   rbx arr  r12 cb  r13 result  r14 index  r15 entry
c_map:
    ENTER
    mov rbx, rdi
    mov r12, rsi
    mov rdi, qword ptr [rbx + ARR_COUNT]
    call c_new
    mov r13, rax
    xor r14d, r14d
1:  cmp r14, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP r15, rbx, r14
    inc r14
    mov rdi, r12
    cmp qword ptr [r12], V_STR
    jne 2f
    lea rsi, [r15 + ENT_VAL]
    call c_callv
    jmp 3f
2:  mov rsi, r15
    call c_callvk
3:  mov r8, rax
    mov r9, rdx
    mov r10, rcx
    IF_ERR_C 9f
    mov rdi, r13
    mov rsi, qword ptr [r15 + ENT_KEY]
    mov rdx, qword ptr [r15 + ENT_KEY + 8]
    mov rcx, qword ptr [r15 + ENT_KEY + 16]
    call c_set
    jmp 1b
9:  mov rax, r13
    LEAVE

# ARR* c_filter(arr, pred, ctx, negate) — the entries (keys kept) for
# which pred(ctx, ent) is true (false when negate)
#   rbx arr  r12 pred  r13 ctx  r14 negate  r15 result  S24 index  S25 entry
c_filter:
    ENTER SLOTS
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    xor edi, edi
    call c_new
    mov r15, rax
    mov qword ptr [rbp + S24], 0
1:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP rsi, rbx, rax
    mov qword ptr [rbp + S25], rsi
    inc qword ptr [rbp + S24]
    mov rdi, r13
    call r12
    test rax, rax
    setne al
    movzx eax, al
    xor rax, r14
    IF_ERR_C 9f
    test rax, rax
    jz 1b
    mov rdi, r15
    mov rsi, qword ptr [rbp + S25]
    mov edx, 1
    call c_put_ent
    jmp 1b
9:  mov rax, r15
    LEAVE

# predicates: (ctx, ent) -> bool
p_truthy:
    mov rax, rsi
    mov rdi, qword ptr [rax + ENT_VAL]
    mov rsi, qword ptr [rax + ENT_VAL + 8]
    mov rdx, qword ptr [rax + ENT_VAL + 16]
    jmp _core_val_truthy
p_cb:
    jmp c_truthy_call
p_wp:
    jmp c_wp_test
p_looseeq:                              # $value == ctx-slot
    mov rax, rdi
    mov r11, rsi
    mov rdi, qword ptr [r11 + ENT_VAL]
    mov rsi, qword ptr [r11 + ENT_VAL + 8]
    mov rdx, qword ptr [r11 + ENT_VAL + 16]
    mov rcx, qword ptr [rax]
    mov r8, qword ptr [rax + 8]
    mov r9, qword ptr [rax + 16]
    jmp _core_val_loose_eq
# in_array(data_get($item, key), values, strict): ctx = [key slot, ARR*, strict]
p_in:
    push rbx
    mov rbx, rdi
    lea rdi, [rsi + ENT_VAL]
    mov rsi, rbx
    call c_data_get
    cmp rax, V_UNDEF
    jne 1f
    mov eax, V_NULL
1:  mov rdi, rax
    mov rsi, rdx
    mov rdx, rcx
    mov rcx, qword ptr [rbx + SLOT_SIZE]
    mov r8, qword ptr [rbx + SLOT_SIZE + 8]
    call c_in
    pop rbx
    ret

# bool c_any(arr, pred, ctx) — some entry satisfies pred
c_any:
    ENTER
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    xor r14d, r14d
1:  cmp r14, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP rsi, rbx, r14
    inc r14
    mov rdi, r13
    call r12
    IF_ERR_C 8f
    test rax, rax
    jz 1b
    mov eax, 1
    LEAVE
8:  xor eax, eax
    LEAVE

# ARR* c_slice(arr, offset, length, has_length) — array_slice(..., true)
#   rbx arr  r12 index  r13 end  r14 count  r15 result
c_slice:
    ENTER
    mov rbx, rdi
    mov r14, qword ptr [rbx + ARR_COUNT]
    cmp rsi, r14
    jg 8f
    cmp rsi, 0
    jge 1f
    add rsi, r14
    jns 1f
    xor esi, esi
1:  mov rax, r14                        # what is left
    sub rax, rsi
    test rcx, rcx
    jz 3f
    cmp rdx, 0
    jge 2f
    add rdx, rax
    jmp 4f
2:  cmp rdx, rax
    cmovg rdx, rax
    jmp 4f
3:  mov rdx, rax
4:  mov r12, rsi
    lea r13, [rsi + rdx]
    cmp rdx, 0
    jle 8f
    mov rdi, rdx
    call c_new
    mov r15, rax
5:  cmp r12, r13
    jae 9f
    ENTP rsi, rbx, r12
    inc r12
    mov rdi, r15
    mov edx, 1
    call c_put_ent
    jmp 5b
8:  xor edi, edi
    call c_new
    LEAVE
9:  mov rax, r15
    LEAVE

# (ptr, len) c_join(list, glue_ptr, glue_len) — implode()
#   rbx list  r12 glue  r13 glue length  r14 n  r15 parts
#   S24 index  S25 total length  S26 the result  S27 its cursor
c_join:
    ENTER SLOTS
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, qword ptr [rbx + ARR_COUNT]
    mov rdi, r14                        # the parts' (ptr, len)
    shl rdi, 4
    add rdi, 16
    call c_alloc
    mov r15, rax
    mov qword ptr [rbp + S24], 0
    mov qword ptr [rbp + S25], 0        # total length
1:  mov rax, qword ptr [rbp + S24]
    cmp rax, r14
    jae 2f
    ENTP r10, rbx, rax
    mov rdi, qword ptr [r10 + ENT_VAL]
    mov rsi, qword ptr [r10 + ENT_VAL + 8]
    mov rdx, qword ptr [r10 + ENT_VAL + 16]
    call _core_val_to_str
    mov rcx, qword ptr [rbp + S24]
    shl rcx, 4
    mov qword ptr [r15 + rcx], rax
    mov qword ptr [r15 + rcx + 8], rdx
    add qword ptr [rbp + S25], rdx
    cmp qword ptr [rbp + S24], 0
    je 11f
    add qword ptr [rbp + S25], r13
11: inc qword ptr [rbp + S24]
    jmp 1b
2:  mov rdi, qword ptr [rbp + S25]
    inc rdi
    call c_alloc
    mov qword ptr [rbp + S26], rax
    mov qword ptr [rbp + S27], rax
    mov qword ptr [rbp + S24], 0
3:  mov rax, qword ptr [rbp + S24]
    cmp rax, r14
    jae 9f
    test rax, rax
    jz 4f
    mov rdi, qword ptr [rbp + S27]
    mov rsi, r12
    mov rdx, r13
    call _core_mem_copy
    mov qword ptr [rbp + S27], rax
4:  mov rcx, qword ptr [rbp + S24]
    shl rcx, 4
    mov rsi, qword ptr [r15 + rcx]
    mov rdx, qword ptr [r15 + rcx + 8]
    mov rdi, qword ptr [rbp + S27]
    call _core_mem_copy
    mov qword ptr [rbp + S27], rax
    inc qword ptr [rbp + S24]
    jmp 3b
9:  mov rax, qword ptr [rbp + S26]
    mov rdx, qword ptr [rbp + S25]
    LEAVE

# void c_merge_into(dst, src) — array_merge's step: int keys renumbered,
# string keys set (overwritten in place)
c_merge_into:
    ENTER
    mov rbx, rdi
    mov r12, rsi
    xor r13d, r13d
1:  cmp r13, qword ptr [r12 + ARR_COUNT]
    jae 9f
    ENTP rsi, r12, r13
    inc r13
    mov rdi, rbx
    xor edx, edx
    call c_put_ent
    jmp 1b
9:  LEAVE

# ARR* c_collapse(arr) — Arr::collapse: the items that are collections or
# arrays, merged
c_collapse:
    ENTER
    mov rbx, rdi
    xor edi, edi
    call c_new
    mov r12, rax
    xor r13d, r13d
1:  cmp r13, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP r10, rbx, r13
    inc r13
    cmp qword ptr [r10 + ENT_VAL], V_ARRAY
    jne 1b
    mov rsi, qword ptr [r10 + ENT_VAL + 8]
    test qword ptr [rsi + ARR_FLAGS], ARRF_OBJECT
    jnz 1b                              # stdClass
    mov rdi, r12
    call c_merge_into
    jmp 1b
9:  mov rax, r12
    LEAVE

# void c_flatten(dst, src, depth) — Arr::flatten (depth <= 0: all the way)
#   rbx dst  r12 src  r13 depth  r14 index  r15 entry  S24 inner index
#   S25 the inner array
c_flatten:
    ENTER SLOTS
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    xor r14d, r14d
1:  cmp r14, qword ptr [r12 + ARR_COUNT]
    jae 9f
    ENTP r15, r12, r14
    inc r14
    cmp qword ptr [r15 + ENT_VAL], V_ARRAY
    jne 5f
    mov r10, qword ptr [r15 + ENT_VAL + 8]
    test qword ptr [r10 + ARR_FLAGS], ARRF_OBJECT
    jnz 5f                              # stdClass is not an array
    cmp r13, 1
    jne 3f
    mov qword ptr [rbp + S25], r10      # depth 1: the array's values
    mov qword ptr [rbp + S24], 0
2:  mov r10, qword ptr [rbp + S25]
    mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [r10 + ARR_COUNT]
    jae 1b
    ENTP r11, r10, rax
    inc qword ptr [rbp + S24]
    mov rdi, rbx
    mov rsi, qword ptr [r11 + ENT_VAL]
    mov rdx, qword ptr [r11 + ENT_VAL + 8]
    mov rcx, qword ptr [r11 + ENT_VAL + 16]
    call c_push
    jmp 2b
3:  mov rdi, rbx
    mov rsi, r10
    lea rdx, [r13 - 1]
    call c_flatten
    jmp 1b
5:  mov rdi, rbx
    mov rsi, qword ptr [r15 + ENT_VAL]
    mov rdx, qword ptr [r15 + ENT_VAL + 8]
    mov rcx, qword ptr [r15 + ENT_VAL + 16]
    call c_push
    jmp 1b
9:  LEAVE

# ARR* c_keys_arg(argv, argc) — $keys = is_array($key) ? $key :
# func_get_args() (a collection counts as its items)
c_keys_arg:
    ENTER
    mov rbx, rdi
    mov r12, rsi
    test r12, r12
    jz 2f
    cmp qword ptr [rbx], V_ARRAY
    jne 2f
    mov rax, qword ptr [rbx + 8]
    test qword ptr [rax + ARR_FLAGS], ARRF_OBJECT
    jnz 2f
    LEAVE
2:  mov rdi, r12
    call _core_arr_new
    mov r13, rax
    xor r14d, r14d
3:  cmp r14, r12
    jae 9f
    imul rsi, r14, SLOT_SIZE
    add rsi, rbx
    mov rdi, r13
    call c_push_slot
    inc r14
    jmp 3b
9:  mov rax, r13
    LEAVE

# ARR* c_toarray(arr) — toArray(): a plain copy whose collection items are
# converted too
c_toarray:
    ENTER
    call c_plain
    mov rbx, rax
    xor r12d, r12d
1:  cmp r12, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP r13, rbx, r12
    inc r12
    mov rdi, qword ptr [r13 + ENT_VAL]
    mov rsi, qword ptr [r13 + ENT_VAL + 8]
    call c_is_coll
    test rax, rax
    jz 1b
    mov rdi, qword ptr [r13 + ENT_VAL + 8]
    call c_toarray
    mov qword ptr [r13 + ENT_VAL + 8], rax
    jmp 1b
9:  mov rax, rbx
    LEAVE

# (t,a,b) c_argdef(argv, argc, i) — value(argument i) (a closure is
# called), null when absent
c_argdef:
    cmp rsi, rdx
    jbe 1f
    imul rdx, rdx, SLOT_SIZE
    add rdi, rdx
    jmp c_value
1:  mov eax, V_NULL
    xor edx, edx
    xor ecx, ecx
    ret

# bool c_arg_null(argv, argc, i) — leaf; argument i absent or null
c_arg_null:
    cmp rsi, rdx
    jbe 1f
    imul rdx, rdx, SLOT_SIZE
    xor eax, eax
    cmp qword ptr [rdi + rdx], V_NULL
    setle al
    ret
1:  mov eax, 1
    ret

# ===========================================================================
#  Methods — basics
#  (in handlers: rbx items, r12 argv, r13 argc; r14/r15/S24.. as arm x22..)
# ===========================================================================
CM cm_all
    mov rdi, rbx
    call c_plain
    RET_ARR rax

CM cm_toarray
    mov rdi, rbx
    call c_toarray
    RET_ARR rax

CM cm_tojson
    mov edi, V_ARRAY
    mov rsi, rbx
    xor edx, edx
    call _core_val_json
    mov rcx, rdx
    mov rdx, rax
    mov eax, V_STR
    LEAVE

CM cm_collect
    mov rdi, rbx
    call c_copy
    RET_ARR rax

CM cm_count
    mov rax, qword ptr [rbx + ARR_COUNT]
    RET_INT rax

CM cm_isempty
    xor eax, eax
    cmp qword ptr [rbx + ARR_COUNT], 0
    sete al
    RET_BOOL rax

CM cm_isnotempty
    mov rax, qword ptr [rbx + ARR_COUNT]
    RET_BOOL rax

CM cm_keys
    mov rdi, qword ptr [rbx + ARR_COUNT]
    call c_new
    mov r14, rax
    xor r15d, r15d
1:  cmp r15, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP rsi, rbx, r15
    inc r15
    mov rdi, r14
    call c_push_slot
    jmp 1b
9:  RET_ARR r14

CM cm_values
    mov rdi, qword ptr [rbx + ARR_COUNT]
    call c_new
    mov r14, rax
    xor r15d, r15d
1:  cmp r15, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP rsi, rbx, r15
    inc r15
    add rsi, ENT_VAL
    mov rdi, r14
    call c_push_slot
    jmp 1b
9:  RET_ARR r14

# first($callback = null, $default = null)
CM cm_first
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_arg_null
    test rax, rax
    jz 5f
    cmp qword ptr [rbx + ARR_COUNT], 0
    je 8f
    mov r10, qword ptr [rbx + ARR_ENTRIES]
    LDV r10, ENT_VAL
    LEAVE
5:  xor r14d, r14d
6:  cmp r14, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP r15, rbx, r14
    inc r14
    mov rdi, r12
    mov rsi, r15
    call c_truthy_call
    IF_ERR_C 8f
    test rax, rax
    jz 6b
    LDV r15, ENT_VAL
    LEAVE
8:  mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argdef
    LEAVE

# last($callback = null, $default = null)
CM cm_last
    mov r14, qword ptr [rbx + ARR_COUNT]
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_arg_null
    test rax, rax
    jz 5f
    test r14, r14
    jz 8f
    dec r14
    ENTP r10, rbx, r14
    LDV r10, ENT_VAL
    LEAVE
5:  test r14, r14
    jz 8f
    dec r14
    ENTP r15, rbx, r14
    mov rdi, r12
    mov rsi, r15
    call c_truthy_call
    IF_ERR_C 8f
    test rax, rax
    jz 5b
    LDV r15, ENT_VAL
    LEAVE
8:  mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argdef
    LEAVE

# get($key, $default = null)
CM cm_get
    NOARG 0, 8f
    mov rdi, rbx
    mov rsi, qword ptr [r12]
    mov rdx, qword ptr [r12 + 8]
    mov rcx, qword ptr [r12 + 16]
    call _core_arr_find
    test rax, rax
    jz 8f
    mov r10, rax
    LDV r10
    LEAVE
8:  mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argdef
    LEAVE

# has($key) / hasAny($key): array_key_exists for every / some key
#   r14 keys  r15 every?  S24 index
CM cm_has
    mov r15d, 1
    jmp 1f
CM cm_hasany
    xor r15d, r15d
    cmp qword ptr [rbx + ARR_COUNT], 0
    je 7f
1:  mov rdi, r12
    mov rsi, r13
    call c_keys_arg
    mov r14, rax
    mov qword ptr [rbp + S24], 0
2:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [r14 + ARR_COUNT]
    jae 6f
    ENTP r10, r14, rax
    inc qword ptr [rbp + S24]
    mov rdi, rbx
    mov rsi, qword ptr [r10 + ENT_VAL]
    mov rdx, qword ptr [r10 + ENT_VAL + 8]
    mov rcx, qword ptr [r10 + ENT_VAL + 16]
    call _core_arr_find
    test rax, rax
    setne al
    movzx eax, al
    cmp rax, r15
    je 2b
    RET_BOOL rax                        # has: a missing key / hasAny: a found one
6:  RET_BOOL r15
7:  xor eax, eax
    RET_BOOL rax

CM cm_map
    NOARG 0, 9f
    mov rdi, rbx
    mov rsi, r12
    call c_map
    RET_ARR rax
9:  RET_NULL

# mapWithKeys($callback): each result array's pairs
#   r14 result  r15 index  S24 the pairs  S25 their index
CM cm_mapwithkeys
    NOARG 0, 9f
    xor edi, edi
    call c_new
    mov r14, rax
    xor r15d, r15d
1:  cmp r15, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP rsi, rbx, r15
    inc r15
    mov rdi, r12
    call c_callvk
    IF_ERR_C 8f
    cmp rax, V_ARRAY
    jne 1b
    mov qword ptr [rbp + S24], rdx
    mov qword ptr [rbp + S25], 0
2:  mov r10, qword ptr [rbp + S24]
    mov rax, qword ptr [rbp + S25]
    cmp rax, qword ptr [r10 + ARR_COUNT]
    jae 1b
    ENTP rsi, r10, rax
    inc qword ptr [rbp + S25]
    mov rdi, r14
    mov edx, 1
    call c_put_ent
    jmp 2b
8:  RET_ARR r14
9:  RET_NULL

# filter($callback = null)
CM cm_filter
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_arg_null
    xor ecx, ecx
    test rax, rax
    jz 1f
    mov rdi, rbx
    LA rsi, p_truthy
    xor edx, edx
    call c_filter
    RET_ARR rax
1:  mov rdi, rbx
    LA rsi, p_cb
    mov rdx, r12
    call c_filter
    RET_ARR rax

# reject($callback = true): a callable removes what it accepts; a value
# removes the items == to it
CM cm_reject
    sub rsp, 32
    mov qword ptr [rsp], V_BOOL         # the default: true
    mov qword ptr [rsp + 8], 1
    mov qword ptr [rsp + 16], 0
    mov r14, rsp
    test r13, r13
    jz 1f
    mov r14, r12
1:  mov rdi, r14
    call c_is_cb
    LA rsi, p_looseeq
    test rax, rax
    jz 2f
    LA rsi, p_cb
2:  mov rdi, rbx
    mov rdx, r14
    mov ecx, 1
    call c_filter
    RET_ARR rax

# each($callback): stops when the callback returns false
CM cm_each
    NOARG 0, 9f
    xor r14d, r14d
1:  cmp r14, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP rsi, rbx, r14
    inc r14
    mov rdi, r12
    call c_callvk
    IF_ERR_C 9f
    cmp rax, V_BOOL
    jne 1b
    test rdx, rdx
    jnz 1b
9:  RET_ARR rbx

SECTION_CONST
.p2align 3
l_c_nullslot: .quad 0, 0, 0         /* a null argument */
SECTION_TEXT

# slot c_argp(argv, argc, i) — leaf; argument i's slot, or a null slot
c_argp:
    cmp rsi, rdx
    jbe 1f
    imul rax, rdx, SLOT_SIZE
    add rax, rdi
    ret
1:  LA rax, l_c_nullslot
    ret

# bool c_argtrue(argv, argc, i) — argument i present and truthy
c_argtrue:
    cmp rsi, rdx
    jbe 1f
    imul rax, rdx, SLOT_SIZE
    add rax, rdi
    mov rdi, qword ptr [rax]
    mov rsi, qword ptr [rax + 8]
    mov rdx, qword ptr [rax + 16]
    jmp _core_val_truthy
1:  xor eax, eax
    ret

# int c_argint(argv, argc, i, default)
c_argint:
    cmp rsi, rdx
    jbe 1f
    imul rax, rdx, SLOT_SIZE
    add rax, rdi
    mov rdi, qword ptr [rax]
    mov rsi, qword ptr [rax + 8]
    mov rdx, qword ptr [rax + 16]
    jmp _core_val_to_int
1:  mov rax, rcx
    ret

# ===========================================================================
#  Methods — retrieval, where
# ===========================================================================

# pluck($value, $key = null)
#   r14 result  r15 index  S24 entry  S25 the value path  S26 1: no key
CM cm_pluck
    xor edi, edi
    call c_new
    mov r14, rax
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_argp
    mov qword ptr [rbp + S25], rax
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_arg_null
    mov qword ptr [rbp + S26], rax
    xor r15d, r15d
    sub rsp, 32
1:  cmp r15, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP rsi, rbx, r15
    mov qword ptr [rbp + S24], rsi
    inc r15
    mov rdi, qword ptr [rbp + S25]
    xor edx, edx
    call c_retr
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    mov qword ptr [rsp + 16], rcx
    IF_ERR_C 9f
    cmp qword ptr [rbp + S26], 0
    je 2f
    mov rdi, r14
    mov rsi, rsp
    call c_push_slot
    jmp 1b
2:  lea rdi, [r12 + SLOT_SIZE]          # its key
    mov rsi, qword ptr [rbp + S24]
    xor edx, edx
    call c_retr
    mov rdi, r14
    mov rsi, rax
    mov r8, qword ptr [rsp]
    mov r9, qword ptr [rsp + 8]
    mov r10, qword ptr [rsp + 16]
    call c_set
    jmp 1b
9:  RET_ARR r14

CM cm_where
    sub rsp, WP_SIZE
    mov rdi, rsp
    mov rsi, r12
    mov rdx, r13
    call c_wp_init
    mov rdi, rbx
    LA rsi, p_wp
    mov rdx, rsp
    xor ecx, ecx
    call c_filter
    RET_ARR rax

# ARR* c_where_kov(arr, key_slot | 0, op, value_slot | 0) — where($key,
# $op, $value) with the record built directly
c_where_kov:
    ENTER
    sub rsp, WP_SIZE
    mov rbx, rdi
    mov r12, rsi
    mov r13, rcx
    mov qword ptr [rsp + WP_KIND], 1
    mov qword ptr [rsp + WP_OP], rdx
    xor eax, eax
    mov qword ptr [rsp + WP_KEY], rax
    mov qword ptr [rsp + WP_KEY + 8], rax
    mov qword ptr [rsp + WP_KEY + 16], rax
    mov qword ptr [rsp + WP_VAL], rax
    mov qword ptr [rsp + WP_VAL + 8], rax
    mov qword ptr [rsp + WP_VAL + 16], rax
    test r12, r12
    jz 1f
    LDV r12
    mov qword ptr [rsp + WP_KEY], rax
    mov qword ptr [rsp + WP_KEY + 8], rdx
    mov qword ptr [rsp + WP_KEY + 16], rcx
1:  test r13, r13
    jz 2f
    LDV r13
    mov qword ptr [rsp + WP_VAL], rax
    mov qword ptr [rsp + WP_VAL + 8], rdx
    mov qword ptr [rsp + WP_VAL + 16], rcx
2:  mov rdi, rbx
    LA rsi, p_wp
    mov rdx, rsp
    xor ecx, ecx
    call c_filter
    LEAVE

# whereStrict($key, $value)
CM cm_wherestrict
    mov rdi, rbx
    mov rsi, r12
    mov edx, OP_ID
    lea rcx, [r12 + SLOT_SIZE]
    cmp r13, 2
    jae 1f
    xor ecx, ecx
1:  call c_where_kov
    RET_ARR rax

# whereNull($key = null) / whereNotNull($key = null)
CM cm_wherenull
    mov edx, OP_ID
    jmp 1f
CM cm_wherenotnull
    mov edx, OP_NID
1:  mov rdi, rbx
    mov rsi, r12
    test r13, r13
    jnz 2f
    xor esi, esi
2:  xor ecx, ecx
    call c_where_kov
    RET_ARR rax

# whereIn($key, $values, $strict = false) and its variants
#   [rsp] ctx: key slot, ARR* values, strict   r14 negate  r15 strict arg
CM cm_wherein
    xor r14d, r14d                      # negate
    mov r15d, 2                         # strict: from argument 2
    jmp 1f
CM cm_whereinstrict
    xor r14d, r14d
    mov r15, -1                         # always strict
    jmp 1f
CM cm_wherenotin
    mov r14d, 1
    mov r15d, 2
    jmp 1f
CM cm_wherenotinstrict
    mov r14d, 1
    mov r15, -1
1:  sub rsp, 48
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_argp
    LDV rax
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    mov qword ptr [rsp + 16], rcx
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argp
    mov rdi, qword ptr [rax]
    mov rsi, qword ptr [rax + 8]
    mov rdx, qword ptr [rax + 16]
    call c_arrayable
    mov qword ptr [rsp + 24], rax
    mov eax, 1
    test r15, r15
    js 2f
    mov rdi, r12
    mov rsi, r13
    mov rdx, r15
    call c_argtrue
2:  mov qword ptr [rsp + 32], rax
    mov rdi, rbx
    LA rsi, p_in
    mov rdx, rsp
    mov rcx, r14
    call c_filter
    RET_ARR rax

# firstWhere($key, $operator = null, $value = null)
CM cm_firstwhere
    sub rsp, WP_SIZE
    mov rdi, rsp
    mov rsi, r12
    mov rdx, r13
    call c_wp_init
    xor r14d, r14d
1:  cmp r14, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP r15, rbx, r14
    inc r14
    mov rdi, rsp
    mov rsi, r15
    call c_wp_test
    IF_ERR_C 8f
    test rax, rax
    jz 1b
    LDV r15, ENT_VAL
    LEAVE
8:  RET_NULL

# ===========================================================================
#  Methods — ordering
# ===========================================================================

# ARR* c_sortby(arr, key_slot, desc) — sortBy: the retrieved values
# ($callback($value, $key) or a data_get path) sorted (asort / arsort),
# the items in that order, keys kept
#   rbx arr  r12 key  r13 desc  r14 retrieved  r15 index / sorted ptrs
#   S24 entry / count  S25 result  S26 index
c_sortby:
    ENTER SLOTS
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov rdi, qword ptr [rbx + ARR_COUNT]
    call _core_arr_new
    mov r14, rax
    xor r15d, r15d
1:  cmp r15, qword ptr [rbx + ARR_COUNT]
    jae 2f
    ENTP rsi, rbx, r15
    mov qword ptr [rbp + S24], rsi
    inc r15
    mov rdi, r12
    mov edx, 1
    call c_retr
    mov r8, rax
    mov r9, rdx
    mov r10, rcx
    mov rax, qword ptr [rbp + S24]
    mov rdi, r14
    mov rsi, qword ptr [rax + ENT_KEY]
    mov rdx, qword ptr [rax + ENT_KEY + 8]
    mov rcx, qword ptr [rax + ENT_KEY + 16]
    call c_set
    cmp qword ptr fs:[T_val_error], 0
    je 1b
2:  mov rdi, r14
    LA rsi, c_cmp_val
    mov rdx, r13
    call c_sort
    mov r15, rax
    mov rdi, qword ptr [r14 + ARR_COUNT]
    mov qword ptr [rbp + S24], rdi
    call c_new
    mov qword ptr [rbp + S25], rax
    mov qword ptr [rbp + S26], 0
3:  mov rcx, qword ptr [rbp + S26]
    cmp rcx, qword ptr [rbp + S24]
    jae 9f
    mov rax, qword ptr [r15 + rcx * 8]
    inc qword ptr [rbp + S26]
    sub rax, qword ptr [r14 + ARR_ENTRIES]
    xor edx, edx
    mov ecx, ENT_SIZE
    div rcx                             # the item's index
    ENTP rsi, rbx, rax
    mov rdi, qword ptr [rbp + S25]
    mov edx, 1
    call c_put_ent
    jmp 3b
9:  mov rax, qword ptr [rbp + S25]
    LEAVE

# sortBy($callback, $options = SORT_REGULAR, $descending = false)
CM cm_sortby
    mov rdi, r12
    mov rsi, r13
    mov edx, 2
    call c_argtrue
    mov r14, rax
    jmp 1f
CM cm_sortbydesc
    mov r14d, 1
1:  mov rdi, r12                        # an array of comparisons (sortByMany)
    call c_is_cb
    test rax, rax
    jnz 2f
    cmp qword ptr [r12], V_ARRAY
    jne 2f
    mov rax, qword ptr [r12 + 8]
    test qword ptr [rax + ARR_FLAGS], ARRF_OBJMASK
    jnz 2f
    LSTR rdi, "sortBy() with several comparisons is not supported"
    call _core_val_set_error
    RET_NULL
2:  mov rdi, rbx
    mov rsi, r12
    test r13, r13
    jnz 3f
    LA rsi, l_c_nullslot
3:  mov rdx, r14
    call c_sortby
    RET_ARR rax

# sortKeys($options = SORT_REGULAR, $descending = false) / sortKeysDesc()
CM cm_sortkeys
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argtrue
    mov rdx, rax
    jmp 1f
CM cm_sortkeysdesc
    mov edx, 1
1:  mov rdi, rbx
    LA rsi, c_cmp_key
    call c_sorted
    RET_ARR rax

# sort($callback = null): uasort with a callable, else asort
CM cm_sort
    test r13, r13
    jz 1f
    mov rdi, r12
    call c_is_cb
    test rax, rax
    jz 1f
    mov rdi, rbx
    LA rsi, c_cmp_user
    mov rdx, r12
    call c_sorted
    RET_ARR rax
1:  mov rdi, rbx
    LA rsi, c_cmp_val
    xor edx, edx
    call c_sorted
    RET_ARR rax

CM cm_sortdesc
    mov rdi, rbx
    LA rsi, c_cmp_val
    mov edx, 1
    call c_sorted
    RET_ARR rax

CM cm_reverse
    mov r14, qword ptr [rbx + ARR_COUNT]
    mov rdi, r14
    call c_new
    mov r15, rax
1:  test r14, r14
    jz 9f
    dec r14
    ENTP rsi, rbx, r14
    mov rdi, r15
    mov edx, 1
    call c_put_ent
    jmp 1b
9:  RET_ARR r15

# unique($key = null, $strict = false) / uniqueStrict($key = null)
#   r14 strict  r15 result  S24 index  S25 entry  S26 inner index / exists
#   S27 the key path
CM cm_unique
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argtrue
    mov r14, rax
    jmp 1f
CM cm_uniquestrict
    mov r14d, 1
1:  xor edi, edi
    call c_new
    mov r15, rax                        # the result
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_arg_null
    test rax, rax
    jz 20f
    test r14, r14
    jnz 20f
    mov qword ptr [rbp + S24], 0        # array_unique(SORT_REGULAR): the first of
10: mov rax, qword ptr [rbp + S24]      # each group of equal values stays
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 90f
    ENTP r10, rbx, rax
    mov qword ptr [rbp + S25], r10
    inc qword ptr [rbp + S24]
    mov qword ptr [rbp + S26], 0
11: mov rax, qword ptr [rbp + S26]
    cmp rax, qword ptr [r15 + ARR_COUNT]
    jae 12f
    ENTP r11, r15, rax
    inc qword ptr [rbp + S26]
    mov r10, qword ptr [rbp + S25]
    mov rdi, qword ptr [r10 + ENT_VAL]
    mov rsi, qword ptr [r10 + ENT_VAL + 8]
    mov rdx, qword ptr [r10 + ENT_VAL + 16]
    mov rcx, qword ptr [r11 + ENT_VAL]
    mov r8, qword ptr [r11 + ENT_VAL + 8]
    mov r9, qword ptr [r11 + ENT_VAL + 16]
    call _core_val_compare
    test eax, eax
    jnz 11b
    jmp 10b                             # a duplicate
12: mov rdi, r15
    mov rsi, qword ptr [rbp + S25]
    mov edx, 1
    call c_put_ent
    jmp 10b
20: xor edi, edi                        # by a key / strictly: in_array($id, $exists)
    call _core_arr_new
    mov qword ptr [rbp + S26], rax
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_argp
    mov qword ptr [rbp + S27], rax
    mov qword ptr [rbp + S24], 0
    sub rsp, 32
21: mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 90f
    ENTP rsi, rbx, rax
    mov qword ptr [rbp + S25], rsi
    inc qword ptr [rbp + S24]
    mov rdi, qword ptr [rbp + S27]
    mov edx, 1
    call c_retr
    IF_ERR_C 90f
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    mov qword ptr [rsp + 16], rcx
    mov rdi, rax
    mov rsi, rdx
    mov rdx, rcx
    mov rcx, qword ptr [rbp + S26]
    mov r8, r14
    call c_in
    test rax, rax
    jnz 21b
    mov rdi, qword ptr [rbp + S26]
    mov rsi, rsp
    call c_push_slot
    mov rdi, r15
    mov rsi, qword ptr [rbp + S25]
    mov edx, 1
    call c_put_ent
    jmp 21b
90: RET_ARR r15

# ===========================================================================
#  Methods — grouping
# ===========================================================================

# groupBy($groupBy, $preserveKeys = false); an array of group keys nests
#   r14 preserve  r15 key slot  S24 next levels (ARR*) | 0  S25 results
#   S26 index  S27 entry  S28 the group keys
#   [rsp] key slot copy, [rsp+32] recursion: recv slot + 2 argv slots
CM cm_groupby
    sub rsp, 112
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argtrue
    mov r14, rax
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_argp
    mov r15, rax
    mov qword ptr [rbp + S24], 0
    mov rdi, r15
    call c_is_cb
    test rax, rax
    jnz 2f
    cmp qword ptr [r15], V_ARRAY
    jne 2f
    mov r10, qword ptr [r15 + 8]
    test qword ptr [r10 + ARR_FLAGS], ARRF_OBJMASK
    jnz 2f
    xor eax, eax                        # array_shift: the first level now
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rax
    mov qword ptr [rsp + 16], rax
    cmp qword ptr [r10 + ARR_COUNT], 0
    je 1f
    mov r11, qword ptr [r10 + ARR_ENTRIES]
    LDV r11, ENT_VAL
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    mov qword ptr [rsp + 16], rcx
    xor edi, edi                        # the rest
    call _core_arr_new
    mov qword ptr [rbp + S24], rax
    mov qword ptr [rbp + S26], 1
11: mov r10, qword ptr [r15 + 8]
    mov rax, qword ptr [rbp + S26]
    cmp rax, qword ptr [r10 + ARR_COUNT]
    jae 1f
    ENTP rsi, r10, rax
    inc qword ptr [rbp + S26]
    add rsi, ENT_VAL
    mov rdi, qword ptr [rbp + S24]
    call c_push_slot
    jmp 11b
1:  mov r15, rsp
2:  xor edi, edi
    call c_new
    mov qword ptr [rbp + S25], rax
    mov qword ptr [rbp + S26], 0
3:  mov rax, qword ptr [rbp + S26]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 50f
    ENTP rsi, rbx, rax
    mov qword ptr [rbp + S27], rsi
    inc qword ptr [rbp + S26]
    mov rdi, r15
    mov edx, 1
    call c_retr
    IF_ERR_C 50f
    cmp rax, V_ARRAY                    # the group keys: an array, or one key
    jne 4f
    test qword ptr [rdx + ARR_FLAGS], ARRF_OBJMASK
    jnz 4f
    mov qword ptr [rbp + S28], rdx
    jmp 5f
4:  mov qword ptr [rsp + 32], rax
    mov qword ptr [rsp + 40], rdx
    mov qword ptr [rsp + 48], rcx
    mov edi, 1
    call _core_arr_new
    mov qword ptr [rbp + S28], rax
    mov rdi, rax
    lea rsi, [rsp + 32]
    call c_push_slot
5:  mov r10, qword ptr [rbp + S28]      # each group key
    mov rax, qword ptr [r10 + ARR_COUNT]
    test rax, rax
    jz 3b
    mov qword ptr [rsp + 56], rax
    mov qword ptr [rsp + 64], 0
6:  mov rax, qword ptr [rsp + 64]
    cmp rax, qword ptr [rsp + 56]
    jae 3b
    inc qword ptr [rsp + 64]
    mov r10, qword ptr [rbp + S28]
    ENTP r11, r10, rax
    LDV r11, ENT_VAL
    cmp rax, V_BOOL                     # bool -> int, null -> ''
    jne 61f
    mov eax, V_INT
61: cmp rax, V_NULL
    jg 62f
    mov eax, V_STR
    LA rdx, l_c_empty
    xor ecx, ecx
62: mov qword ptr [rsp + 72], rax
    mov qword ptr [rsp + 80], rdx
    mov qword ptr [rsp + 88], rcx
    mov rdi, qword ptr [rbp + S25]
    mov rsi, rax
    call _core_arr_find
    test rax, rax
    jz 63f
    mov rdi, qword ptr [rax + SLOT_A]
    jmp 64f
63: xor edi, edi
    call c_new
    mov qword ptr [rsp + 96], rax
    mov r8d, V_ARRAY
    mov r9, rax
    xor r10d, r10d
    mov rdi, qword ptr [rbp + S25]
    mov rsi, qword ptr [rsp + 72]
    mov rdx, qword ptr [rsp + 80]
    mov rcx, qword ptr [rsp + 88]
    call c_set
    mov rdi, qword ptr [rsp + 96]
64: test r14, r14
    jz 65f
    mov rsi, qword ptr [rbp + S27]      # offsetSet($key, $value)
    mov edx, 1
    call c_put_ent
    jmp 6b
65: mov r10, qword ptr [rbp + S27]      # offsetSet(null, $value)
    mov rsi, qword ptr [r10 + ENT_VAL]
    mov rdx, qword ptr [r10 + ENT_VAL + 8]
    mov rcx, qword ptr [r10 + ENT_VAL + 16]
    call c_push
    jmp 6b
50: mov rax, qword ptr [rbp + S24]      # nested levels: each group grouped again
    test rax, rax
    jz 59f
    cmp qword ptr [rax + ARR_COUNT], 0
    je 59f
    mov qword ptr [rbp + S26], 0
51: mov r10, qword ptr [rbp + S25]
    mov rax, qword ptr [rbp + S26]
    cmp rax, qword ptr [r10 + ARR_COUNT]
    jae 59f
    ENTP r11, r10, rax
    mov qword ptr [rbp + S27], r11
    inc qword ptr [rbp + S26]
    mov qword ptr [rsp + 32], V_ARRAY   # recv
    mov rax, qword ptr [r11 + ENT_VAL + 8]
    mov qword ptr [rsp + 40], rax
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], V_ARRAY   # argv[0]: the remaining levels
    mov rax, qword ptr [rbp + S24]
    mov qword ptr [rsp + 64], rax
    mov qword ptr [rsp + 72], 0
    mov qword ptr [rsp + 80], V_BOOL    # argv[1]: preserve
    mov qword ptr [rsp + 88], r14
    mov qword ptr [rsp + 96], 0
    lea rdi, [rsp + 32]
    lea rsi, [rsp + 56]
    mov edx, 2
    call cm_groupby
    mov r11, qword ptr [rbp + S27]
    mov qword ptr [r11 + ENT_VAL + 8], rdx
    jmp 51b
59: mov rax, qword ptr [rbp + S25]
    RET_ARR rax

# keyBy($keyBy)
#   r14 key path  r15 result  S24 index  S25 entry
CM cm_keyby
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_argp
    mov r14, rax
    xor edi, edi
    call c_new
    mov r15, rax
    mov qword ptr [rbp + S24], 0
1:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP rsi, rbx, rax
    mov qword ptr [rbp + S25], rsi
    inc qword ptr [rbp + S24]
    mov rdi, r14
    mov edx, 1
    call c_retr
    IF_ERR_C 9f
    mov r11, qword ptr [rbp + S25]
    mov r8, qword ptr [r11 + ENT_VAL]
    mov r9, qword ptr [r11 + ENT_VAL + 8]
    mov r10, qword ptr [r11 + ENT_VAL + 16]
    mov rdi, r15
    mov rsi, rax
    call c_set
    jmp 1b
9:  RET_ARR r15

# countBy($countBy = null)
CM cm_countby
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_argp
    mov r14, rax
    xor edi, edi
    call c_new
    mov r15, rax
    mov qword ptr [rbp + S24], 0
1:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP rsi, rbx, rax
    inc qword ptr [rbp + S24]
    mov rdi, r14
    mov edx, 1
    call c_retr                         # (a null countBy: data_get(v, null) = v)
    IF_ERR_C 9f
    mov rdi, r15
    mov rsi, rax
    call _core_arr_slot
    mov r10, qword ptr [rax + 8]
    cmp qword ptr [rax], V_INT
    je 2f
    xor r10d, r10d
2:  inc r10
    mov qword ptr [rax], V_INT
    mov qword ptr [rax + 8], r10
    mov qword ptr [rax + 16], 0
    jmp 1b
9:  RET_ARR r15

# partition($key, $operator = null, $value = null) -> [passed, failed]
#   r14 passed  r15 failed  S24 index / result  S25 entry
CM cm_partition
    sub rsp, WP_SIZE
    mov rdi, rsp
    mov rsi, r12
    mov rdx, r13
    call c_wp_init
    xor edi, edi
    call c_new
    mov r14, rax
    xor edi, edi
    call c_new
    mov r15, rax
    mov qword ptr [rbp + S24], 0
1:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP rsi, rbx, rax
    mov qword ptr [rbp + S25], rsi
    inc qword ptr [rbp + S24]
    cmp r13, 1
    jne 2f
    mov rdi, r12                        # one argument: valueRetriever($key)
    mov edx, 1
    call c_retr
    mov rdi, rax
    mov rsi, rdx
    mov rdx, rcx
    call _core_val_truthy
    jmp 3f
2:  mov rdi, rsp
    call c_wp_test
3:  IF_ERR_C 8f
    mov rdi, r15
    test rax, rax
    cmovnz rdi, r14
    mov rsi, qword ptr [rbp + S25]
    mov edx, 1
    call c_put_ent
    jmp 1b
8:  mov edi, 2
    call c_new
    mov qword ptr [rbp + S24], rax
    mov rdi, rax
    mov esi, V_ARRAY
    mov rdx, r14
    xor ecx, ecx
    call c_push
    mov rdi, qword ptr [rbp + S24]
    mov esi, V_ARRAY
    mov rdx, r15
    xor ecx, ecx
    call c_push
    mov rax, qword ptr [rbp + S24]
    RET_ARR rax

# chunk($size, $preserveKeys = true)
#   r14 size  r15 preserve  S24 result  S25 index  S26 the chunk
CM cm_chunk
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    xor ecx, ecx
    call c_argint
    mov r14, rax
    mov r15d, 1
    cmp r13, 2
    jb 1f
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argtrue
    mov r15, rax
1:  xor edi, edi
    call c_new
    mov qword ptr [rbp + S24], rax
    cmp r14, 0
    jle 9f
    mov qword ptr [rbp + S25], 0
2:  mov rax, qword ptr [rbp + S25]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 9f
    xor edx, edx
    div r14
    test rdx, rdx
    jnz 3f
    mov rdi, r14                        # a new chunk
    call c_new
    mov qword ptr [rbp + S26], rax
    mov rdi, qword ptr [rbp + S24]
    mov esi, V_ARRAY
    mov rdx, rax
    xor ecx, ecx
    call c_push
3:  mov rax, qword ptr [rbp + S25]
    ENTP rsi, rbx, rax
    inc qword ptr [rbp + S25]
    mov rdi, qword ptr [rbp + S26]
    mov rdx, r15
    call c_put_ent
    jmp 2b
9:  mov rax, qword ptr [rbp + S24]
    RET_ARR rax

# ===========================================================================
#  Methods — strings, aggregates
# ===========================================================================

# implode($value, $glue = null)
#   r14 the list
CM cm_implode
    mov rdi, r12
    call c_is_cb
    test rax, rax
    jz 2f
    mov rdi, rbx                        # a callable: implode($glue ?? '', map)
    mov rsi, r12
    call c_map
    mov r14, rax
    mov edx, 1
    jmp 5f
2:  cmp qword ptr [rbx + ARR_COUNT], 0   # rows / objects: pluck($value)
    je 4f
    mov r10, qword ptr [rbx + ARR_ENTRIES]
    mov rax, qword ptr [r10 + ENT_VAL]
    cmp rax, V_ARRAY
    je 3f
    cmp rax, V_OBJECT
    jne 4f
3:  sub rsp, 32                         # a receiver slot for pluck
    mov qword ptr [rsp], V_ARRAY
    mov qword ptr [rsp + 8], rbx
    mov qword ptr [rsp + 16], 0
    mov rdi, rsp
    mov rsi, r12
    mov edx, 1
    call cm_pluck
    add rsp, 32
    mov r14, rdx
    mov edx, 1
    jmp 5f
4:  mov r14, rbx                        # implode($value ?? '', $items)
    xor edx, edx
5:  mov rdi, r12
    mov rsi, r13
    call c_argp
    mov rdi, qword ptr [rax]
    mov rsi, qword ptr [rax + 8]
    mov rdx, qword ptr [rax + 16]
    cmp rdi, V_NULL
    jg 6f
    LA rax, l_c_empty
    xor edx, edx
    jmp 7f
6:  call _core_val_to_str
7:  mov rdi, r14
    mov rsi, rax
    call c_join
    mov rcx, rdx
    mov rdx, rax
    mov eax, V_STR
    LEAVE

# join($glue, $finalGlue = '')
#   r14 count  r15, S24 the final glue  S25 the last entry  S26, S27 the
#   joined head  S28 the last value's string
CM cm_join
    cmp r13, 2
    jb 1f
    mov rdi, qword ptr [r12 + SLOT_SIZE]
    mov rsi, qword ptr [r12 + SLOT_SIZE + 8]
    mov rdx, qword ptr [r12 + SLOT_SIZE + 16]
    call _core_val_to_str
    mov r15, rax
    mov qword ptr [rbp + S24], rdx
    test rdx, rdx
    jnz 2f
1:  ARGV 0
    call _core_val_to_str
    mov rdi, rbx
    mov rsi, rax
    call c_join
    mov rcx, rdx
    mov rdx, rax
    mov eax, V_STR
    LEAVE
2:  mov r14, qword ptr [rbx + ARR_COUNT]
    test r14, r14
    jnz 3f
    mov eax, V_STR
    LA rdx, l_c_empty
    xor ecx, ecx
    LEAVE
3:  dec r14
    ENTP r10, rbx, r14
    mov qword ptr [rbp + S25], r10
    test r14, r14
    jnz 4f
    LDV r10, ENT_VAL                    # one item: the item itself
    LEAVE
4:  mov rdi, rbx                        # implode($glue) of all but the last
    xor esi, esi
    mov rdx, r14
    mov ecx, 1
    call c_slice
    mov qword ptr [rbp + S26], rax
    ARGV 0
    call _core_val_to_str
    mov rdi, qword ptr [rbp + S26]
    mov rsi, rax
    call c_join
    mov qword ptr [rbp + S26], rax
    mov qword ptr [rbp + S27], rdx
    mov r10, qword ptr [rbp + S25]
    mov rdi, qword ptr [r10 + ENT_VAL]
    mov rsi, qword ptr [r10 + ENT_VAL + 8]
    mov rdx, qword ptr [r10 + ENT_VAL + 16]
    call _core_val_to_str
    mov qword ptr [rbp + S28], rax
    mov r14, rdx
    mov rdi, qword ptr [rbp + S27]
    add rdi, qword ptr [rbp + S24]
    lea rdi, [rdi + r14 + 1]
    call c_alloc
    mov qword ptr [rbp + S25], rax
    mov rdi, rax
    mov rsi, qword ptr [rbp + S26]
    mov rdx, qword ptr [rbp + S27]
    call _core_mem_copy
    mov rdi, rax
    mov rsi, r15
    mov rdx, qword ptr [rbp + S24]
    call _core_mem_copy
    mov rdi, rax
    mov rsi, qword ptr [rbp + S28]
    mov rdx, r14
    call _core_mem_copy
    mov rdx, qword ptr [rbp + S25]
    mov rcx, qword ptr [rbp + S27]
    add rcx, qword ptr [rbp + S24]
    add rcx, r14
    mov eax, V_STR
    LEAVE

# sum($callback = null): reduce(fn ($r, $item) => $r + $callback($item), 0)
#   r14 path  r15 index  S25..S27 the sum
CM cm_sum
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_argp
    mov r14, rax
    mov qword ptr [rbp + S25], V_INT
    mov qword ptr [rbp + S26], 0
    mov qword ptr [rbp + S27], 0
    xor r15d, r15d
1:  cmp r15, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP rsi, rbx, r15
    inc r15
    mov rdi, r14
    xor edx, edx
    call c_retr
    call c_acc_add
    IF_ERR_C 9f
    jmp 1b
9:  mov rax, qword ptr [rbp + S25]
    mov rdx, qword ptr [rbp + S26]
    mov rcx, qword ptr [rbp + S27]
    LEAVE

# leaf-framed helper of cm_sum / cm_avg (their frame: rbp): S25..S27 +=
# (rax, rdx, rcx)
c_acc_add:
    sub rsp, 8
    mov r8, rdx
    mov r9, rcx
    mov rcx, rax
    mov rdi, qword ptr [rbp + S25]
    mov rsi, qword ptr [rbp + S26]
    mov rdx, qword ptr [rbp + S27]
    call _core_val_add
    mov qword ptr [rbp + S25], rax
    mov qword ptr [rbp + S26], rdx
    mov qword ptr [rbp + S27], rcx
    add rsp, 8
    ret

# avg($callback = null) / average(): the non-null values' mean, or null
#   r14 path  r15 index  S25..S27 the sum  S28 how many
CM cm_avg
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_argp
    mov r14, rax
    mov qword ptr [rbp + S25], V_INT
    mov qword ptr [rbp + S26], 0
    mov qword ptr [rbp + S27], 0
    mov qword ptr [rbp + S28], 0
    xor r15d, r15d
1:  cmp r15, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP rsi, rbx, r15
    inc r15
    mov rdi, r14
    xor edx, edx
    call c_retr
    cmp rax, V_NULL
    jle 1b
    inc qword ptr [rbp + S28]
    call c_acc_add
    IF_ERR_C 8f
    jmp 1b
8:  cmp qword ptr [rbp + S28], 0
    je 9f
    mov rdi, qword ptr [rbp + S25]
    mov rsi, qword ptr [rbp + S26]
    mov rdx, qword ptr [rbp + S27]
    mov ecx, V_INT
    mov r8, qword ptr [rbp + S28]
    xor r9d, r9d
    call _core_val_div
    LEAVE
9:  RET_NULL

# min($callback = null) / max(): the smallest / largest non-null retrieved
# value ($value < $result; max: $result < $value), null when none
#   r14 path  r15 index  S25..S27 the result  S28 max?
CM cm_min
    mov qword ptr [rbp + S28], 0
    jmp 1f
CM cm_max
    mov qword ptr [rbp + S28], 1
1:  mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_argp
    mov r14, rax
    mov qword ptr [rbp + S25], V_NULL
    mov qword ptr [rbp + S26], 0
    mov qword ptr [rbp + S27], 0
    xor r15d, r15d
    sub rsp, 32
2:  cmp r15, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP rsi, rbx, r15
    inc r15
    mov rdi, r14
    xor edx, edx
    call c_retr
    IF_ERR_C 9f
    cmp rax, V_NULL
    jle 2b
    cmp qword ptr [rbp + S25], V_NULL
    jle 5f
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    mov qword ptr [rsp + 16], rcx
    cmp qword ptr [rbp + S28], 0
    jne 3f
    mov rdi, rax                        # min: $value < $result
    mov rsi, rdx
    mov rdx, rcx
    mov rcx, qword ptr [rbp + S25]
    mov r8, qword ptr [rbp + S26]
    mov r9, qword ptr [rbp + S27]
    jmp 4f
3:  mov r8, rdx                         # max: $result < $value
    mov r9, rcx
    mov rcx, rax
    mov rdi, qword ptr [rbp + S25]
    mov rsi, qword ptr [rbp + S26]
    mov rdx, qword ptr [rbp + S27]
4:  call _core_val_compare
    test eax, eax
    jns 2b
    mov rax, qword ptr [rsp]
    mov rdx, qword ptr [rsp + 8]
    mov rcx, qword ptr [rsp + 16]
5:  mov qword ptr [rbp + S25], rax
    mov qword ptr [rbp + S26], rdx
    mov qword ptr [rbp + S27], rcx
    jmp 2b
9:  mov rax, qword ptr [rbp + S25]
    mov rdx, qword ptr [rbp + S26]
    mov rcx, qword ptr [rbp + S27]
    LEAVE

# median($key = null)
#   r14 path  r15 the values  S24 index / count  S25 sorted ptrs  S26 half
CM cm_median
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_argp
    mov r14, rax
    xor edi, edi                        # the non-null values (pluck)
    call c_new
    mov r15, rax
    mov qword ptr [rbp + S24], 0
1:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 2f
    ENTP rsi, rbx, rax
    inc qword ptr [rbp + S24]
    mov rdi, r14
    xor edx, edx
    call c_retr
    cmp rax, V_NULL
    jle 1b
    mov rdi, r15
    mov rsi, rax
    call c_push
    jmp 1b
2:  IF_ERR_C 9f
    mov rax, qword ptr [r15 + ARR_COUNT]
    mov qword ptr [rbp + S24], rax
    test rax, rax
    jz 9f
    mov rdi, r15                        # sort()->values()
    LA rsi, c_cmp_val
    xor edx, edx
    call c_sort
    mov qword ptr [rbp + S25], rax
    mov rcx, qword ptr [rbp + S24]
    shr rcx, 1
    mov qword ptr [rbp + S26], rcx
    test qword ptr [rbp + S24], 1
    jz 3f
    mov r10, qword ptr [rax + rcx * 8]  # odd: the middle one
    LDV r10, ENT_VAL
    LEAVE
3:  mov r10, qword ptr [rax + rcx * 8 - 8]  # even: the two middle ones' average
    mov rcx, qword ptr [r10 + ENT_VAL]      #   (0 + $a + $b) / 2
    mov r8, qword ptr [r10 + ENT_VAL + 8]
    mov r9, qword ptr [r10 + ENT_VAL + 16]
    mov edi, V_INT
    xor esi, esi
    xor edx, edx
    call _core_val_add
    mov rdi, rax
    mov rsi, rdx
    mov rdx, rcx
    mov rax, qword ptr [rbp + S25]
    mov rcx, qword ptr [rbp + S26]
    mov r10, qword ptr [rax + rcx * 8]
    mov rcx, qword ptr [r10 + ENT_VAL]
    mov r8, qword ptr [r10 + ENT_VAL + 8]
    mov r9, qword ptr [r10 + ENT_VAL + 16]
    call _core_val_add
    mov rdi, rax
    mov rsi, rdx
    mov rdx, rcx
    mov ecx, V_INT
    mov r8d, 2
    xor r9d, r9d
    call _core_val_div
    LEAVE
9:  RET_NULL

# ===========================================================================
#  Methods — tests
# ===========================================================================

# contains($key, $operator = null, $value = null) / some() /
# doesntContain(): one argument: a callable is tried on ($value, $key),
# anything else is in_array(); more: operatorForWhere
#   r15 negate
CM cm_doesntcontain
    mov r15d, 1
    jmp 1f
CM cm_contains
    xor r15d, r15d
1:  cmp r13, 1
    jne 5f
    mov rdi, r12
    call c_is_cb
    test rax, rax
    jz 3f
    mov rdi, rbx
    LA rsi, p_cb
    mov rdx, r12
    call c_any
    jmp 8f
3:  ARGV 0
    mov rcx, rbx
    xor r8d, r8d
    call c_in
    jmp 8f
5:  sub rsp, WP_SIZE
    mov rdi, rsp
    mov rsi, r12
    mov rdx, r13
    call c_wp_init
    mov rdi, rbx
    LA rsi, p_wp
    mov rdx, rsp
    call c_any
8:  xor rax, r15
    RET_BOOL rax

# containsStrict($key, $value = null): two arguments: data_get($item,
# $key) === $value; a callable: array_any($items, $key); else in_array
# strictly
CM cm_containsstrict
    cmp r13, 2
    jne 3f
    mov rdi, rbx
    mov rsi, r12
    mov edx, OP_ID
    lea rcx, [r12 + SLOT_SIZE]
    call c_where_kov
    mov rax, qword ptr [rax + ARR_COUNT]
    RET_BOOL rax
3:  mov rdi, r12                        # a callable: array_any($items, $key)
    call c_is_cb
    test rax, rax
    jz 5f
    mov rdi, rbx
    LA rsi, p_cb
    mov rdx, r12
    call c_any
    RET_BOOL rax
5:  ARGV 0
    mov rcx, rbx
    mov r8d, 1
    call c_in
    RET_BOOL rax

# every($key, $operator = null, $value = null)
CM cm_every
    cmp r13, 1
    jne 5f
    xor r14d, r14d                      # valueRetriever($key)($value, $key)
1:  cmp r14, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP rsi, rbx, r14
    inc r14
    mov rdi, r12
    mov edx, 1
    call c_retr
    mov rdi, rax
    mov rsi, rdx
    mov rdx, rcx
    call _core_val_truthy
    IF_ERR_C 7f
    test rax, rax
    jnz 1b
7:  xor eax, eax
    RET_BOOL rax
5:  sub rsp, WP_SIZE
    mov rdi, rsp
    mov rsi, r12
    mov rdx, r13
    call c_wp_init
    mov rdi, rbx
    LA rsi, p_wp
    mov rdx, rsp
    mov ecx, 1
    call c_filter                       # the failures
    cmp qword ptr [rax + ARR_COUNT], 0
    jne 7b
8:  mov eax, 1
    RET_BOOL rax

# search($value, $strict = false): the first key, or false
#   r14 index  r15 strict  S24 callable?  S25 entry
CM cm_search
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argtrue
    mov r15, rax
    mov rdi, r12
    call c_is_cb
    mov qword ptr [rbp + S24], rax
    xor r14d, r14d
1:  cmp r14, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP rsi, rbx, r14
    mov qword ptr [rbp + S25], rsi
    inc r14
    cmp qword ptr [rbp + S24], 0
    je 2f
    mov rdi, r12
    call c_truthy_call
    IF_ERR_C 8f
    test rax, rax
    jz 1b
    jmp 5f
2:  mov r10, rsi
    mov rdi, qword ptr [r10 + ENT_VAL]
    mov rsi, qword ptr [r10 + ENT_VAL + 8]
    mov rdx, qword ptr [r10 + ENT_VAL + 16]
    mov rcx, qword ptr [r12]
    mov r8, qword ptr [r12 + 8]
    mov r9, qword ptr [r12 + 16]
    test r15, r15
    jz 3f
    call _core_val_strict_eq
    jmp 4f
3:  call _core_val_loose_eq
4:  test rax, rax
    jz 1b
5:  mov r10, qword ptr [rbp + S25]
    LDV r10, ENT_KEY
    LEAVE
8:  xor eax, eax
    RET_BOOL rax

# firstOrFail($key = null, $operator = null, $value = null)
CM cm_firstorfail
    sub rsp, WP_SIZE
    test r13, r13
    jz 1f
    mov rdi, rsp
    mov rsi, r12
    mov rdx, r13
    call c_wp_init
1:  xor r14d, r14d
2:  cmp r14, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP r15, rbx, r14
    inc r14
    test r13, r13
    jz 5f
    mov rdi, rsp
    mov rsi, r15
    call c_wp_test
    IF_ERR_C 9f
    test rax, rax
    jz 2b
5:  LDV r15, ENT_VAL
    LEAVE
8:  LA rdi, l_c_inf
    LA rsi, l_c_empty
    call _core_val_throw
9:  RET_NULL

# whereBetween($key, $values): >= the first and <= the last
#   r14 the bounds  r15 the first filter
CM cm_wherebetween
    sub rsp, 32
    mov rdi, qword ptr [r12 + SLOT_SIZE]
    mov rsi, qword ptr [r12 + SLOT_SIZE + 8]
    mov rdx, qword ptr [r12 + SLOT_SIZE + 16]
    call c_arrayable
    mov r14, rax
    xor eax, eax
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rax
    mov qword ptr [rsp + 16], rax
    cmp qword ptr [r14 + ARR_COUNT], 0
    je 1f
    mov r10, qword ptr [r14 + ARR_ENTRIES]
    LDV r10, ENT_VAL
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    mov qword ptr [rsp + 16], rcx
1:  mov rdi, rbx
    mov rsi, r12
    mov edx, OP_GE
    mov rcx, rsp
    call c_where_kov
    mov r15, rax
    xor eax, eax
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rax
    mov qword ptr [rsp + 16], rax
    mov rax, qword ptr [r14 + ARR_COUNT]
    test rax, rax
    jz 2f
    dec rax
    ENTP r10, r14, rax
    LDV r10, ENT_VAL
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    mov qword ptr [rsp + 16], rcx
2:  mov rdi, r15
    mov rsi, r12
    mov edx, OP_LE
    mov rcx, rsp
    call c_where_kov
    RET_ARR rax

# ===========================================================================
#  Methods — changing the collection (return $this)
# ===========================================================================

# push(...$values)
CM cm_push
    xor r14d, r14d
1:  cmp r14, r13
    jae 9f
    imul rsi, r14, SLOT_SIZE
    add rsi, r12
    inc r14
    mov rdi, rbx
    call c_push_slot
    jmp 1b
9:  RET_ARR rbx

# add($item)
CM cm_add
    test r13, r13
    jz 9f
    mov rdi, rbx
    mov rsi, r12
    call c_push_slot
9:  RET_ARR rbx

# put($key, $value): a null key appends
CM cm_put
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argp
    mov r14, rax
    cmp qword ptr [r12], V_NULL
    jg 1f
    mov rdi, rbx
    mov rsi, r14
    call c_push_slot
    RET_ARR rbx
1:  mov rdi, rbx
    mov rsi, r12
    mov rdx, r14
    call c_set_slot
    RET_ARR rbx

# prepend($value, $key = null): no key: array_unshift (integer keys
# renumbered); a key: [$key => $value] + $items
#   r14 result  r15 the value slot  S24 index  S25 entry
CM cm_prepend
    xor edi, edi
    call c_new
    mov r14, rax
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_argp
    mov r15, rax
    cmp r13, 2
    jae 5f
    mov rdi, r14
    mov rsi, r15
    call c_push_slot
    mov qword ptr [rbp + S24], 0
1:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP rsi, rbx, rax
    inc qword ptr [rbp + S24]
    mov rdi, r14
    xor edx, edx
    call c_put_ent
    jmp 1b
5:  mov rdi, r14
    lea rsi, [r12 + SLOT_SIZE]
    mov rdx, r15
    call c_set_slot
    mov qword ptr [rbp + S24], 0
6:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP r10, rbx, rax
    mov qword ptr [rbp + S25], r10
    inc qword ptr [rbp + S24]
    mov rdi, r14
    mov rsi, qword ptr [r10 + ENT_KEY]
    mov rdx, qword ptr [r10 + ENT_KEY + 8]
    mov rcx, qword ptr [r10 + ENT_KEY + 16]
    call _core_arr_find
    test rax, rax
    jnz 6b
    mov rdi, r14
    mov rsi, qword ptr [rbp + S25]
    mov edx, 1
    call c_put_ent
    jmp 6b
8:  mov rdi, rbx
    mov rsi, r14
    call c_assign
    RET_ARR rbx

# pull($key, $default = null): the value (or the default), removed
CM cm_pull
    mov rdi, rbx
    mov rsi, qword ptr [r12]
    mov rdx, qword ptr [r12 + 8]
    mov rcx, qword ptr [r12 + 16]
    call c_index
    test rax, rax
    js 8f
    ENTP r10, rbx, rax
    mov r14, qword ptr [r10 + ENT_VAL]
    mov r15, qword ptr [r10 + ENT_VAL + 8]
    mov r11, qword ptr [r10 + ENT_VAL + 16]
    mov qword ptr [rbp + S24], r11
    mov rdi, rbx
    mov rsi, rax
    call c_remove
    mov rax, r14
    mov rdx, r15
    mov rcx, qword ptr [rbp + S24]
    LEAVE
8:  mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argdef
    LEAVE

# forget($keys)
CM cm_forget
    NOARG 0, 9f
    ARGV 0
    call c_arrayable
    mov r14, rax
    xor r15d, r15d
1:  cmp r15, qword ptr [r14 + ARR_COUNT]
    jae 9f
    ENTP r10, r14, r15
    inc r15
    mov rdi, rbx
    mov rsi, qword ptr [r10 + ENT_VAL]
    mov rdx, qword ptr [r10 + ENT_VAL + 8]
    mov rcx, qword ptr [r10 + ENT_VAL + 16]
    call c_index
    test rax, rax
    js 1b
    mov rdi, rbx
    mov rsi, rax
    call c_remove
    jmp 1b
9:  RET_ARR rbx

# transform($callback): the items replaced by map($callback)
CM cm_transform
    NOARG 0, 9f
    mov rdi, rbx
    mov rsi, r12
    call c_map
    mov rdi, rbx
    mov rsi, rax
    call c_assign
9:  RET_ARR rbx

# pop($count = 1) / shift($count = 1)
#   r14 count  r15 result  S28 1: shift
CM cm_pop
    mov qword ptr [rbp + S28], 0
    jmp 1f
CM cm_shift
    mov qword ptr [rbp + S28], 1
1:  mov rdi, r12
    mov rsi, r13
    xor edx, edx
    mov ecx, 1
    call c_argint
    mov r14, rax
    cmp r14, 1
    jl 7f
    jg 5f
    call c_take1                        # one: the item (null when empty)
    LEAVE
5:  xor edi, edi                        # more: a collection of them
    call c_new
    mov r15, rax
6:  test r14, r14
    jz 8f
    cmp qword ptr [rbx + ARR_COUNT], 0
    je 8f
    dec r14
    call c_take1
    mov rdi, r15
    mov rsi, rax
    call c_push
    jmp 6b
7:  xor edi, edi
    call c_new
    mov r15, rax
8:  RET_ARR r15

# (t,a,b) c_take1 — inside cm_pop/cm_shift (rbx items, [rbp + S28] 1:
# shift; keeps their rbp): array_pop / array_shift
c_take1:
    sub rsp, 40
    mov rax, qword ptr [rbx + ARR_COUNT]
    test rax, rax
    jz 8f
    cmp qword ptr [rbp + S28], 0
    jne 5f
    dec rax                             # pop
    ENTP r11, rbx, rax
    mov r8, qword ptr [r11 + ENT_VAL]
    mov r9, qword ptr [r11 + ENT_VAL + 8]
    mov r10, qword ptr [r11 + ENT_VAL + 16]
    mov qword ptr [rsp], r8
    mov qword ptr [rsp + 8], r9
    mov qword ptr [rsp + 16], r10
    mov qword ptr [rbx + ARR_COUNT], rax
    cmp qword ptr [r11 + ENT_KEY], V_INT    # the next key goes back down
    jne 9f
    mov r10, qword ptr [rbx + ARR_NEXT]
    dec r10
    cmp qword ptr [r11 + ENT_KEY + 8], r10
    jne 9f
    mov qword ptr [rbx + ARR_NEXT], r10
    jmp 9f
5:  mov r11, qword ptr [rbx + ARR_ENTRIES]  # shift: the rest, integer keys renumbered
    mov r8, qword ptr [r11 + ENT_VAL]
    mov r9, qword ptr [r11 + ENT_VAL + 8]
    mov r10, qword ptr [r11 + ENT_VAL + 16]
    mov qword ptr [rsp], r8
    mov qword ptr [rsp + 8], r9
    mov qword ptr [rsp + 16], r10
    push r14
    push r15
    xor edi, edi
    call c_new
    mov r14, rax
    mov r15d, 1
6:  cmp r15, qword ptr [rbx + ARR_COUNT]
    jae 7f
    ENTP rsi, rbx, r15
    inc r15
    mov rdi, r14
    xor edx, edx
    call c_put_ent
    jmp 6b
7:  mov rdi, rbx
    mov rsi, r14
    call c_assign
    pop r15
    pop r14
    jmp 9f
8:  mov qword ptr [rsp], 0
    mov qword ptr [rsp + 8], 0
    mov qword ptr [rsp + 16], 0
9:  mov rax, qword ptr [rsp]
    mov rdx, qword ptr [rsp + 8]
    mov rcx, qword ptr [rsp + 16]
    add rsp, 40
    ret

# ===========================================================================
#  Methods — new collections
# ===========================================================================

# merge($items): array_merge
CM cm_merge
    xor edi, edi
    call c_new
    mov r14, rax
    mov rdi, rax
    mov rsi, rbx
    call c_merge_into
    test r13, r13
    jz 9f
    ARGV 0
    call c_arrayable
    mov rdi, r14
    mov rsi, rax
    call c_merge_into
9:  RET_ARR r14

# union($items): $items + ...
#   r14 result  r15 the items  S24 index  S25 entry
CM cm_union
    mov rdi, rbx
    call c_copy
    mov r14, rax
    test r13, r13
    jz 9f
    ARGV 0
    call c_arrayable
    mov r15, rax
    mov qword ptr [rbp + S24], 0
1:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [r15 + ARR_COUNT]
    jae 9f
    ENTP r10, r15, rax
    mov qword ptr [rbp + S25], r10
    inc qword ptr [rbp + S24]
    mov rdi, r14
    mov rsi, qword ptr [r10 + ENT_KEY]
    mov rdx, qword ptr [r10 + ENT_KEY + 8]
    mov rcx, qword ptr [r10 + ENT_KEY + 16]
    call _core_arr_find
    test rax, rax
    jnz 1b
    mov rdi, r14
    mov rsi, qword ptr [rbp + S25]
    mov edx, 1
    call c_put_ent
    jmp 1b
9:  RET_ARR r14

# concat($source): each value pushed
CM cm_concat
    mov rdi, rbx
    call c_copy
    mov r14, rax
    test r13, r13
    jz 9f
    ARGV 0
    call c_arrayable
    mov r15, rax
    mov qword ptr [rbp + S24], 0
1:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [r15 + ARR_COUNT]
    jae 9f
    ENTP rsi, r15, rax
    inc qword ptr [rbp + S24]
    add rsi, ENT_VAL
    mov rdi, r14
    call c_push_slot
    jmp 1b
9:  RET_ARR r14

# flatten($depth = INF)
CM cm_flatten
    xor r14d, r14d
    test r13, r13
    jz 1f
    cmp qword ptr [r12], V_FLOAT        # INF (any float: all the way)
    je 1f
    ARGV 0
    call _core_val_to_int
    mov r14, rax
1:  xor edi, edi
    call c_new
    mov r15, rax
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r14
    call c_flatten
    RET_ARR r15

CM cm_collapse
    mov rdi, rbx
    call c_collapse
    RET_ARR rax

# flatMap($callback): map()->collapse()
CM cm_flatmap
    NOARG 0, 9f
    mov rdi, rbx
    mov rsi, r12
    call c_map
    mov rdi, rax
    call c_collapse
    RET_ARR rax
9:  RET_NULL

.equ S29, -88                       /* handlers: one more local */

# flip(): array_flip (only int and string values can be keys)
CM cm_flip
    xor edi, edi
    call c_new
    mov r14, rax
    xor r15d, r15d
1:  cmp r15, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP r10, rbx, r15
    inc r15
    mov rax, qword ptr [r10 + ENT_VAL]
    cmp rax, V_INT
    je 2f
    cmp rax, V_STR
    jne 1b
2:  mov rdi, r14
    lea rsi, [r10 + ENT_VAL]
    lea rdx, [r10 + ENT_KEY]
    call c_set_slot
    jmp 1b
9:  RET_ARR r14

# slice($offset, $length = null)
CM cm_slice
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    xor ecx, ecx
    call c_argint
    mov r14, rax
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_arg_null
    xor rax, 1
    mov r15, rax
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    xor ecx, ecx
    call c_argint
    mov rdx, rax
    mov rdi, rbx
    mov rsi, r14
    mov rcx, r15
    call c_slice
    RET_ARR rax

# take($limit): a negative limit takes from the end
CM cm_take
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    xor ecx, ecx
    call c_argint
    xor esi, esi
    mov rdx, rax
    test rax, rax
    jns 1f
    mov rsi, rax
    neg rdx
1:  mov rdi, rbx
    mov ecx, 1
    call c_slice
    RET_ARR rax

# skip($count)
CM cm_skip
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    xor ecx, ecx
    call c_argint
    mov rsi, rax
    mov rdi, rbx
    xor edx, edx
    xor ecx, ecx
    call c_slice
    RET_ARR rax

# forPage($page, $perPage): slice(max(0, ($page - 1) * $perPage), $perPage)
CM cm_forpage
    mov rdi, r12
    mov rsi, r13
    xor edx, edx
    mov ecx, 1
    call c_argint
    mov r14, rax
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    xor ecx, ecx
    call c_argint
    mov rdx, rax
    lea rsi, [r14 - 1]
    imul rsi, rdx
    xor eax, eax
    test rsi, rsi
    cmovs rsi, rax
    mov rdi, rbx
    mov ecx, 1
    call c_slice
    RET_ARR rax

# only($keys) / except($keys): the items with / without those keys (a
# null argument: all of them)
#   r14 keys  r15 result  S24 index  S25 entry  S28 1: except
CM cm_only
    mov qword ptr [rbp + S28], 0
    jmp 1f
CM cm_except
    mov qword ptr [rbp + S28], 1
1:  mov rdi, r12
    mov rsi, r13
    xor edx, edx
    call c_arg_null
    test rax, rax
    jz 2f
    mov rdi, rbx
    call c_copy
    RET_ARR rax
2:  mov rdi, r12
    mov rsi, r13
    call c_keys_arg
    mov r14, rax
    xor edi, edi
    call c_new
    mov r15, rax
    mov qword ptr [rbp + S24], 0
3:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP r10, rbx, rax
    mov qword ptr [rbp + S25], r10
    inc qword ptr [rbp + S24]
    mov rdi, qword ptr [r10 + ENT_KEY]
    mov rsi, qword ptr [r10 + ENT_KEY + 8]
    mov rdx, qword ptr [r10 + ENT_KEY + 16]
    mov rcx, r14
    call c_key_in
    cmp rax, qword ptr [rbp + S28]      # only: in the order of the items
    je 3b
    mov rdi, r15
    mov rsi, qword ptr [rbp + S25]
    mov edx, 1
    call c_put_ent
    jmp 3b
9:  RET_ARR r15

# bool c_key_in(kt, ka, kb, ARR* keys) — a key equals some value of keys
# once both are array keys
#   rbx keys  r12..r14 the key  r15 index
c_key_in:
    ENTER
    mov rbx, rcx
    call _core_arr_norm_key
    mov r12, rax
    mov r13, rdx
    mov r14, rcx
    xor r15d, r15d
1:  cmp r15, qword ptr [rbx + ARR_COUNT]
    jae 8f
    ENTP r10, rbx, r15
    inc r15
    mov rdi, qword ptr [r10 + ENT_VAL]
    mov rsi, qword ptr [r10 + ENT_VAL + 8]
    mov rdx, qword ptr [r10 + ENT_VAL + 16]
    call _core_arr_norm_key
    cmp rax, r12
    jne 1b
    cmp rax, V_INT
    jne 2f
    cmp rdx, r13
    jne 1b
    jmp 7f
2:  cmp rcx, r14
    jne 1b
    mov rdi, rdx
    mov rsi, r13
    mov rdx, r14
    call _core_mem_eq
    test rax, rax
    jz 1b
7:  mov eax, 1
    LEAVE
8:  xor eax, eax
    LEAVE

# diff($items) / intersect($items): (string) comparisons, keys kept
#   r14 result  r15 the others  S24 index  S25 entry  S26, S27 its string
#   S28 1: diff  S29 inner index
CM cm_diff
    mov qword ptr [rbp + S28], 1
    jmp 1f
CM cm_intersect
    mov qword ptr [rbp + S28], 0
1:  xor edi, edi
    call c_new
    mov r14, rax
    test r13, r13
    jz 9f
    ARGV 0
    call c_arrayable
    mov r15, rax
    mov qword ptr [rbp + S24], 0
2:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP r10, rbx, rax
    mov qword ptr [rbp + S25], r10
    inc qword ptr [rbp + S24]
    mov rdi, qword ptr [r10 + ENT_VAL]
    mov rsi, qword ptr [r10 + ENT_VAL + 8]
    mov rdx, qword ptr [r10 + ENT_VAL + 16]
    call _core_val_to_str
    mov qword ptr [rbp + S26], rax
    mov qword ptr [rbp + S27], rdx
    mov qword ptr [rbp + S29], 0        # found among the others?
3:  mov rax, qword ptr [rbp + S29]
    cmp rax, qword ptr [r15 + ARR_COUNT]
    jae 4f
    ENTP r10, r15, rax
    inc qword ptr [rbp + S29]
    mov rdi, qword ptr [r10 + ENT_VAL]
    mov rsi, qword ptr [r10 + ENT_VAL + 8]
    mov rdx, qword ptr [r10 + ENT_VAL + 16]
    call _core_val_to_str
    cmp rdx, qword ptr [rbp + S27]
    jne 3b
    mov rdi, rax
    mov rsi, qword ptr [rbp + S26]
    call _core_mem_eq
    test rax, rax
    jz 3b
    mov eax, 1
    jmp 5f
4:  xor eax, eax
5:  cmp rax, qword ptr [rbp + S28]
    je 2b                               # diff: found / intersect: not found
    mov rdi, r14
    mov rsi, qword ptr [rbp + S25]
    mov edx, 1
    call c_put_ent
    jmp 2b
9:  RET_ARR r14

# diffKeys($items) / intersectByKeys($items)
CM cm_diffkeys
    mov qword ptr [rbp + S28], 1
    jmp 1f
CM cm_intersectbykeys
    mov qword ptr [rbp + S28], 0
1:  xor edi, edi
    call c_new
    mov r14, rax
    test r13, r13
    jz 9f
    ARGV 0
    call c_arrayable
    mov r15, rax
    mov qword ptr [rbp + S24], 0
2:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP r10, rbx, rax
    mov qword ptr [rbp + S25], r10
    inc qword ptr [rbp + S24]
    mov rdi, r15
    mov rsi, qword ptr [r10 + ENT_KEY]
    mov rdx, qword ptr [r10 + ENT_KEY + 8]
    mov rcx, qword ptr [r10 + ENT_KEY + 16]
    call _core_arr_find
    test rax, rax
    setne al
    movzx eax, al
    cmp rax, qword ptr [rbp + S28]
    je 2b
    mov rdi, r14
    mov rsi, qword ptr [rbp + S25]
    mov edx, 1
    call c_put_ent
    jmp 2b
9:  RET_ARR r14

# combine($values): array_combine
CM cm_combine
    ARGV 0
    call c_arrayable
    mov r14, rax
    mov rdi, qword ptr [rbx + ARR_COUNT]
    cmp rdi, qword ptr [r14 + ARR_COUNT]
    jne 8f
    call c_new
    mov r15, rax
    mov qword ptr [rbp + S24], 0
1:  mov rax, qword ptr [rbp + S24]
    cmp rax, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP rsi, rbx, rax
    ENTP rdx, r14, rax
    inc qword ptr [rbp + S24]
    add rsi, ENT_VAL
    add rdx, ENT_VAL
    mov rdi, r15
    call c_set_slot
    jmp 1b
8:  LA rdi, l_c_valerr
    LA rsi, l_c_combine
    call _core_val_throw
    RET_NULL
9:  RET_ARR r15

# zip(...$items): array_map(fn (...$v) => new Collection($v), $this, ...)
#   [rsp] the arrays (<= 8)  r14 index  r15 the longest  S24 result
#   S25 the row  S26 its collection  S27 the array
CM cm_zip
    sub rsp, 64
    cmp r13, 7
    ja 80f
    mov qword ptr [rsp], rbx
    mov r15, qword ptr [rbx + ARR_COUNT]
    xor r14d, r14d
1:  cmp r14, r13
    jae 2f
    imul rax, r14, SLOT_SIZE
    add rax, r12
    mov rdi, qword ptr [rax]
    mov rsi, qword ptr [rax + 8]
    mov rdx, qword ptr [rax + 16]
    call c_arrayable
    inc r14
    mov qword ptr [rsp + r14 * 8], rax
    mov rax, qword ptr [rax + ARR_COUNT]
    cmp rax, r15
    cmova r15, rax
    jmp 1b
2:  mov rdi, r15
    call c_new
    mov qword ptr [rbp + S24], rax
    mov qword ptr [rbp + S25], 0        # the row
3:  mov rax, qword ptr [rbp + S25]
    cmp rax, r15
    jae 9f
    lea rdi, [r13 + 1]
    call c_new
    mov qword ptr [rbp + S26], rax
    mov qword ptr [rbp + S27], 0        # the array
4:  mov rax, qword ptr [rbp + S27]
    cmp rax, r13
    ja 6f
    mov r10, qword ptr [rsp + rax * 8]
    inc qword ptr [rbp + S27]
    mov rax, qword ptr [rbp + S25]
    cmp rax, qword ptr [r10 + ARR_COUNT]
    jae 5f
    ENTP rsi, r10, rax
    add rsi, ENT_VAL
    mov rdi, qword ptr [rbp + S26]
    call c_push_slot
    jmp 4b
5:  mov rdi, qword ptr [rbp + S26]
    mov esi, V_NULL
    xor edx, edx
    xor ecx, ecx
    call c_push
    jmp 4b
6:  mov rdi, qword ptr [rbp + S24]
    mov esi, V_ARRAY
    mov rdx, qword ptr [rbp + S26]
    xor ecx, ecx
    call c_push
    inc qword ptr [rbp + S25]
    jmp 3b
80: LSTR rdi, "zip() takes at most 7 arguments here"
    call _core_val_set_error
    RET_NULL
9:  mov rax, qword ptr [rbp + S24]
    RET_ARR rax

# reduce($callback, $initial = null): $carry = $callback($carry, $value, $key)
#   [rsp] the carry  r14 index  r15 entry
CM cm_reduce
    sub rsp, 32
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_argp
    LDV rax
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    mov qword ptr [rsp + 16], rcx
    test r13, r13
    jz 9f
    xor r14d, r14d
1:  cmp r14, qword ptr [rbx + ARR_COUNT]
    jae 9f
    ENTP r15, rbx, r14
    inc r14
    mov rdi, r12
    mov esi, 3
    mov rdx, rsp
    lea rcx, [r15 + ENT_VAL]
    lea r8, [r15 + ENT_KEY]
    call c_calls
    mov rdi, rsp
    mov rsi, rax
    call c_store
    IF_ERR_C 9f
    jmp 1b
9:  LDV rsp
    LEAVE

# pipe($callback): $callback($this)
CM cm_pipe
    NOARG 0, 9f
    mov rdi, r12
    mov rsi, rbx
    xor edx, edx
    call c_callself
    LEAVE
9:  RET_NULL

# tap($callback): $callback($this); $this
CM cm_tap
    NOARG 0, 9f
    mov rdi, r12
    mov rsi, rbx
    xor edx, edx
    call c_callself
9:  RET_ARR rbx

# when($value, $callback, $default = null) / unless(...): the callback (or
# the default) with ($this, $value); its result, or $this when null. With no
# callback Laravel returns a higher-order proxy: not provided.
#   [rsp] the value  r14 the callable's slot  S28 1: unless
CM cm_unless
    mov qword ptr [rbp + S28], 1
    jmp 1f
CM cm_when
    mov qword ptr [rbp + S28], 0
1:  cmp r13, 2
    jb 80f
    sub rsp, 32
    mov rdi, r12                        # $value: a closure is called with $this
    call c_is_cb
    test rax, rax
    jz 2f
    mov rdi, r12
    mov rsi, rbx
    xor edx, edx
    call c_callself
    jmp 3f
2:  LDV r12
3:  mov rdi, rsp
    mov rsi, rax
    call c_store
    mov rdi, qword ptr [rsp]
    mov rsi, qword ptr [rsp + 8]
    mov rdx, qword ptr [rsp + 16]
    call _core_val_truthy
    xor rax, qword ptr [rbp + S28]
    lea r14, [r12 + SLOT_SIZE]          # the callback
    test rax, rax
    jnz 4f
    mov rdi, r12                        # the default, when given
    mov rsi, r13
    mov edx, 2
    call c_arg_null
    test rax, rax
    jnz 8f
    lea r14, [r12 + (2 * SLOT_SIZE)]
4:  mov rdi, r14
    mov rsi, rbx
    mov rdx, rsp
    call c_callself
    cmp rax, V_NULL
    jle 8f
    LEAVE
8:  RET_ARR rbx
80: LSTR rdi, "Higher-order collection proxies are not supported"
    call _core_val_set_error
    RET_NULL

# whenEmpty($callback, $default = null) / whenNotEmpty(...):
# when($this->isEmpty(), ...)
#   r14 the callable's slot  r15 the condition  S28 1: whenNotEmpty
CM cm_whennotempty
    mov qword ptr [rbp + S28], 1
    jmp 1f
CM cm_whenempty
    mov qword ptr [rbp + S28], 0
1:  xor eax, eax
    cmp qword ptr [rbx + ARR_COUNT], 0
    sete al
    xor rax, qword ptr [rbp + S28]
    mov r15, rax                        # the condition's value
    mov r14, r12
    test rax, rax
    jnz 4f
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call c_arg_null
    test rax, rax
    jnz 8f
    lea r14, [r12 + SLOT_SIZE]
4:  test r13, r13
    jz 8f
    sub rsp, 32
    mov qword ptr [rsp], V_BOOL
    mov qword ptr [rsp + 8], r15
    mov qword ptr [rsp + 16], 0
    mov rdi, r14
    mov rsi, rbx
    mov rdx, rsp
    call c_callself
    cmp rax, V_NULL
    jle 8f
    LEAVE
8:  RET_ARR rbx

CM cm_jsonserialize
    mov rdi, rbx
    call c_toarray
    RET_ARR rax

SECTION_CSTRING
l_c_combine: .asciz "array_combine(): Argument #1 ($keys) and argument #2 ($values) must have the same number of elements"
SECTION_TEXT

# method name (lower case) -> handler
SECTION_CSTRING
l_cm_all: .asciz "all"
l_cm_toarray: .asciz "toarray"
l_cm_tojson: .asciz "tojson"
l_cm_jsonserialize: .asciz "jsonserialize"
l_cm_collect: .asciz "collect"
l_cm_count: .asciz "count"
l_cm_isempty: .asciz "isempty"
l_cm_isnotempty: .asciz "isnotempty"
l_cm_keys: .asciz "keys"
l_cm_values: .asciz "values"
l_cm_first: .asciz "first"
l_cm_last: .asciz "last"
l_cm_get: .asciz "get"
l_cm_has: .asciz "has"
l_cm_hasany: .asciz "hasany"
l_cm_map: .asciz "map"
l_cm_mapwithkeys: .asciz "mapwithkeys"
l_cm_filter: .asciz "filter"
l_cm_reject: .asciz "reject"
l_cm_each: .asciz "each"
l_cm_pluck: .asciz "pluck"
l_cm_where: .asciz "where"
l_cm_wherestrict: .asciz "wherestrict"
l_cm_wherenull: .asciz "wherenull"
l_cm_wherenotnull: .asciz "wherenotnull"
l_cm_wherein: .asciz "wherein"
l_cm_whereinstrict: .asciz "whereinstrict"
l_cm_wherenotin: .asciz "wherenotin"
l_cm_wherenotinstrict: .asciz "wherenotinstrict"
l_cm_wherebetween: .asciz "wherebetween"
l_cm_firstwhere: .asciz "firstwhere"
l_cm_sortby: .asciz "sortby"
l_cm_sortbydesc: .asciz "sortbydesc"
l_cm_sortkeys: .asciz "sortkeys"
l_cm_sortkeysdesc: .asciz "sortkeysdesc"
l_cm_sort: .asciz "sort"
l_cm_sortdesc: .asciz "sortdesc"
l_cm_reverse: .asciz "reverse"
l_cm_unique: .asciz "unique"
l_cm_uniquestrict: .asciz "uniquestrict"
l_cm_groupby: .asciz "groupby"
l_cm_keyby: .asciz "keyby"
l_cm_countby: .asciz "countby"
l_cm_partition: .asciz "partition"
l_cm_chunk: .asciz "chunk"
l_cm_implode: .asciz "implode"
l_cm_join: .asciz "join"
l_cm_sum: .asciz "sum"
l_cm_avg: .asciz "avg"
l_cm_average: .asciz "average"
l_cm_min: .asciz "min"
l_cm_max: .asciz "max"
l_cm_median: .asciz "median"
l_cm_contains: .asciz "contains"
l_cm_some: .asciz "some"
l_cm_doesntcontain: .asciz "doesntcontain"
l_cm_containsstrict: .asciz "containsstrict"
l_cm_every: .asciz "every"
l_cm_search: .asciz "search"
l_cm_firstorfail: .asciz "firstorfail"
l_cm_push: .asciz "push"
l_cm_add: .asciz "add"
l_cm_put: .asciz "put"
l_cm_prepend: .asciz "prepend"
l_cm_pull: .asciz "pull"
l_cm_forget: .asciz "forget"
l_cm_transform: .asciz "transform"
l_cm_pop: .asciz "pop"
l_cm_shift: .asciz "shift"
l_cm_merge: .asciz "merge"
l_cm_union: .asciz "union"
l_cm_concat: .asciz "concat"
l_cm_flatten: .asciz "flatten"
l_cm_collapse: .asciz "collapse"
l_cm_flatmap: .asciz "flatmap"
l_cm_flip: .asciz "flip"
l_cm_slice: .asciz "slice"
l_cm_take: .asciz "take"
l_cm_skip: .asciz "skip"
l_cm_forpage: .asciz "forpage"
l_cm_only: .asciz "only"
l_cm_except: .asciz "except"
l_cm_diff: .asciz "diff"
l_cm_intersect: .asciz "intersect"
l_cm_diffkeys: .asciz "diffkeys"
l_cm_intersectbykeys: .asciz "intersectbykeys"
l_cm_combine: .asciz "combine"
l_cm_zip: .asciz "zip"
l_cm_reduce: .asciz "reduce"
l_cm_pipe: .asciz "pipe"
l_cm_tap: .asciz "tap"
l_cm_when: .asciz "when"
l_cm_unless: .asciz "unless"
l_cm_whenempty: .asciz "whenempty"
l_cm_whennotempty: .asciz "whennotempty"
SECTION_CONST
.p2align 3
l_c_methods:
    .quad l_cm_all, cm_all
    .quad l_cm_toarray, cm_toarray
    .quad l_cm_tojson, cm_tojson
    .quad l_cm_jsonserialize, cm_jsonserialize
    .quad l_cm_collect, cm_collect
    .quad l_cm_count, cm_count
    .quad l_cm_isempty, cm_isempty
    .quad l_cm_isnotempty, cm_isnotempty
    .quad l_cm_keys, cm_keys
    .quad l_cm_values, cm_values
    .quad l_cm_first, cm_first
    .quad l_cm_last, cm_last
    .quad l_cm_get, cm_get
    .quad l_cm_has, cm_has
    .quad l_cm_hasany, cm_hasany
    .quad l_cm_map, cm_map
    .quad l_cm_mapwithkeys, cm_mapwithkeys
    .quad l_cm_filter, cm_filter
    .quad l_cm_reject, cm_reject
    .quad l_cm_each, cm_each
    .quad l_cm_pluck, cm_pluck
    .quad l_cm_where, cm_where
    .quad l_cm_wherestrict, cm_wherestrict
    .quad l_cm_wherenull, cm_wherenull
    .quad l_cm_wherenotnull, cm_wherenotnull
    .quad l_cm_wherein, cm_wherein
    .quad l_cm_whereinstrict, cm_whereinstrict
    .quad l_cm_wherenotin, cm_wherenotin
    .quad l_cm_wherenotinstrict, cm_wherenotinstrict
    .quad l_cm_wherebetween, cm_wherebetween
    .quad l_cm_firstwhere, cm_firstwhere
    .quad l_cm_sortby, cm_sortby
    .quad l_cm_sortbydesc, cm_sortbydesc
    .quad l_cm_sortkeys, cm_sortkeys
    .quad l_cm_sortkeysdesc, cm_sortkeysdesc
    .quad l_cm_sort, cm_sort
    .quad l_cm_sortdesc, cm_sortdesc
    .quad l_cm_reverse, cm_reverse
    .quad l_cm_unique, cm_unique
    .quad l_cm_uniquestrict, cm_uniquestrict
    .quad l_cm_groupby, cm_groupby
    .quad l_cm_keyby, cm_keyby
    .quad l_cm_countby, cm_countby
    .quad l_cm_partition, cm_partition
    .quad l_cm_chunk, cm_chunk
    .quad l_cm_implode, cm_implode
    .quad l_cm_join, cm_join
    .quad l_cm_sum, cm_sum
    .quad l_cm_avg, cm_avg
    .quad l_cm_average, cm_avg
    .quad l_cm_min, cm_min
    .quad l_cm_max, cm_max
    .quad l_cm_median, cm_median
    .quad l_cm_contains, cm_contains
    .quad l_cm_some, cm_contains
    .quad l_cm_doesntcontain, cm_doesntcontain
    .quad l_cm_containsstrict, cm_containsstrict
    .quad l_cm_every, cm_every
    .quad l_cm_search, cm_search
    .quad l_cm_firstorfail, cm_firstorfail
    .quad l_cm_push, cm_push
    .quad l_cm_add, cm_add
    .quad l_cm_put, cm_put
    .quad l_cm_prepend, cm_prepend
    .quad l_cm_pull, cm_pull
    .quad l_cm_forget, cm_forget
    .quad l_cm_transform, cm_transform
    .quad l_cm_pop, cm_pop
    .quad l_cm_shift, cm_shift
    .quad l_cm_merge, cm_merge
    .quad l_cm_union, cm_union
    .quad l_cm_concat, cm_concat
    .quad l_cm_flatten, cm_flatten
    .quad l_cm_collapse, cm_collapse
    .quad l_cm_flatmap, cm_flatmap
    .quad l_cm_flip, cm_flip
    .quad l_cm_slice, cm_slice
    .quad l_cm_take, cm_take
    .quad l_cm_skip, cm_skip
    .quad l_cm_forpage, cm_forpage
    .quad l_cm_only, cm_only
    .quad l_cm_except, cm_except
    .quad l_cm_diff, cm_diff
    .quad l_cm_intersect, cm_intersect
    .quad l_cm_diffkeys, cm_diffkeys
    .quad l_cm_intersectbykeys, cm_intersectbykeys
    .quad l_cm_combine, cm_combine
    .quad l_cm_zip, cm_zip
    .quad l_cm_reduce, cm_reduce
    .quad l_cm_pipe, cm_pipe
    .quad l_cm_tap, cm_tap
    .quad l_cm_when, cm_when
    .quad l_cm_unless, cm_unless
    .quad l_cm_whenempty, cm_whenempty
    .quad l_cm_whennotempty, cm_whennotempty
    .quad 0, 0
SECTION_TEXT
