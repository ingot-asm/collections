// ============================================================================
//  Illuminate\Support\Collection (AArch64) — D6. Contract: ENGINE.md
//  "Collection".
//
//  A Collection is a V_ARRAY whose ARR has ARRF_COLL: its entries are the
//  items. It is an object: holders share it (_core_arr_cow never copies it), so
//  push/put/forget/transform… change it in place for everyone; methods that
//  return a new collection build a new array. JSON, counting, foreach,
//  $c[k] and isset() see the items like an array's.
//
//  Entry points (the module's whole API):
//    (t,a,b) _collections_method(recv_slot, name_ptr, name_len, argv, argc)
//    (t,a,b) _collections_construct(argv, argc)      new Collection($items)
//    (ptr,len) _collections_to_str(t,a,b)            __toString (toJson)
//    (t,a,b) _collections_prop(t,a,b, name_ptr, name_len)   __get: throws
//    helper handlers (Support/registry.s): _collections_fn_collect, _collections_fn_make, _collections_fn_wrap,
//      _collections_fn_empty, _collections_fn_times, _collections_fn_range   (argv, argc)
//
//  Method handlers are (t,a,b) h(recv_slot, argv, argc); in them
//  x19 = the items (ARR*), x20 = argv, x21 = argc.
// ============================================================================
.include "ingot.inc"

// --- method handler frame and results ---------------------------------------
.macro CM name
\name:
    ENTER
    ldr x19, [x0, #SLOT_A]
    mov x20, x1
    mov x21, x2
.endm

// x\reg = address of argument \i
.macro ARGP reg, i
    add \reg, x20, #(\i * SLOT_SIZE)
.endm

// argument \i as (x0, x1, x2)
.macro ARGV i
    ldp x0, x1, [x20, #(\i * SLOT_SIZE)]
    ldr x2, [x20, #(\i * SLOT_SIZE + 16)]
.endm

// branch to \label when argument \i was not passed
.macro NOARG i, label
    cmp x21, #(\i + 1)
    b.lo \label
.endm

.macro RET_ARR reg                  // a collection / array: V_ARRAY \reg
    mov x1, \reg
    mov x0, #V_ARRAY
    mov x2, #0
    LEAVE
.endm

.macro RET_NULL
    mov x0, #V_NULL
    mov x1, #0
    mov x2, #0
    LEAVE
.endm

.macro RET_BOOL reg                 // \reg = 0 / nonzero
    cmp \reg, #0
    cset x1, ne
    mov x0, #V_BOOL
    mov x2, #0
    LEAVE
.endm

.macro RET_INT reg
    mov x1, \reg
    mov x0, #V_INT
    mov x2, #0
    LEAVE
.endm

// x\reg = entry \i of the array in \arr (clobbers x9)
.macro ENTP reg, arr, i
    ldr \reg, [\arr, #ARR_ENTRIES]
    mov x9, #ENT_SIZE
    madd \reg, \i, x9, \reg
.endm

// where-predicate record (c_wp_init / c_wp_test), on the caller's stack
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
.p2align 2

// ===========================================================================
//  Core helpers (standard ABI: x19-x28 preserved)
// ===========================================================================

// ARR* c_new(cap) — an empty collection
c_new:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl _core_arr_new
    ldr x9, [x0, #ARR_FLAGS]
    orr x9, x9, #ARRF_COLL
    str x9, [x0, #ARR_FLAGS]
    ldp x29, x30, [sp], #16
    ret

// ARR* c_plain(src) — a plain array copy of src (no object flags)
c_plain:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl _core_arr_clone
    ldr x9, [x0, #ARR_FLAGS]
    and x9, x9, #4                  // only Value's ARRF_HASINT stays
    str x9, [x0, #ARR_FLAGS]
    ldp x29, x30, [sp], #16
    ret

// ARR* c_copy(src) — a collection holding a copy of src's entries
c_copy:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl _core_arr_clone
    ldr x9, [x0, #ARR_FLAGS]
    and x9, x9, #4                  // Value's ARRF_HASINT
    orr x9, x9, #ARRF_COLL
    str x9, [x0, #ARR_FLAGS]
    ldp x29, x30, [sp], #16
    ret

// void c_store(slot, t, a, b) — leaf; store a copy (undefined → null; an
// array loses its owner: copy-on-write)
c_store:
    cmn x1, #1
    b.ne 1f
    mov x1, #V_NULL
    mov x2, #0
    mov x3, #0
1:  stp x1, x2, [x0]
    str x3, [x0, #16]
    cmp x1, #V_ARRAY
    b.ne 2f
    str xzr, [x2, #ARR_OWNER]
2:  ret

// void c_push(arr, t, a, b) — $arr[] = value
c_push:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x1, x2, [sp, #16]
    str x3, [sp, #32]
    bl _core_arr_push
    ldp x1, x2, [sp, #16]
    ldr x3, [sp, #32]
    bl c_store
    ldp x29, x30, [sp], #48
    ret

// void c_set(arr, kt, ka, kb, t, a, b) — $arr[key] = value (key normalised)
c_set:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x4, x5, [sp, #16]
    str x6, [sp, #32]
    bl _core_arr_slot
    ldp x1, x2, [sp, #16]
    ldr x3, [sp, #32]
    bl c_store
    ldp x29, x30, [sp], #48
    ret

// void c_put_ent(arr, ent, keep) — copy an entry: its key is kept when it
// is a string or keep != 0, else the value is appended
c_put_ent:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x9, [x1, #ENT_KEY]
    cmp x9, #V_INT
    b.ne 1f
    cbnz x2, 1f
    ldp x9, x2, [x1, #ENT_VAL]
    ldr x3, [x1, #ENT_VAL + 16]
    mov x1, x9
    bl c_push
    b 9f
1:  mov x9, x1
    ldp x1, x2, [x9, #ENT_KEY]
    ldr x3, [x9, #ENT_KEY + 16]
    ldp x4, x5, [x9, #ENT_VAL]
    ldr x6, [x9, #ENT_VAL + 16]
    bl c_set
9:  ldp x29, x30, [sp], #16
    ret

// void c_push_slot(arr, slot) / c_set_slot(arr, kslot, vslot)
c_push_slot:
    ldp x9, x2, [x1]
    ldr x3, [x1, #16]
    mov x1, x9
    b c_push
c_set_slot:
    mov x9, x1
    mov x10, x2
    ldp x1, x2, [x9]
    ldr x3, [x9, #16]
    ldp x4, x5, [x10]
    ldr x6, [x10, #16]
    b c_set

// void c_remove(arr, i) — leaf; drop entry i (later entries move down;
// ARR_NEXT is kept, as PHP's unset)
c_remove:
    ldr x9, [x0, #ARR_COUNT]
    cmp x1, x9
    b.hs 9f
    sub x9, x9, #1
    str x9, [x0, #ARR_COUNT]
    ldr x10, [x0, #ARR_ENTRIES]
    mov x11, #ENT_SIZE
    madd x10, x1, x11, x10          // dst
    sub x12, x9, x1
    mul x12, x12, x11               // bytes to move
1:  cbz x12, 9f
    ldp x13, x14, [x10, #ENT_SIZE]
    stp x13, x14, [x10], #16
    sub x12, x12, #16
    b 1b
9:  ret

// i c_index(arr, kt, ka, kb) — the entry index of a key, or -1
c_index:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl _core_arr_find
    cbz x0, 8f
    ldr x9, [x19, #ARR_ENTRIES]
    sub x0, x0, x9
    sub x0, x0, #ENT_VAL
    mov x9, #ENT_SIZE
    udiv x0, x0, x9
    b 9f
8:  mov x0, #-1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// void c_assign(dst, src) — leaf; dst takes over src's entries (in place:
// the collection object keeps its identity)
c_assign:
    ldp x9, x10, [x1, #ARR_COUNT]
    stp x9, x10, [x0, #ARR_COUNT]
    ldp x9, x10, [x1, #ARR_NEXT]
    stp x9, x10, [x0, #ARR_NEXT]
    ldr x9, [x1, #ARR_INDEX]        // V1: the key index goes with them
    str x9, [x0, #ARR_INDEX]
    ldr x9, [x1, #ARR_FLAGS]        // and Value's ARRF_HASINT
    and x9, x9, #4
    ldr x10, [x0, #ARR_FLAGS]
    and x10, x10, #-5
    orr x10, x10, x9
    str x10, [x0, #ARR_FLAGS]
    ret

// bool c_is_cb(slot) — leaf; useAsCallable: a closure (strings never)
c_is_cb:
    ldp x9, x10, [x0]
    cmp x9, #V_OBJECT
    b.ne 1f
    cmp x10, #OBJ_CLOSURE
    cset x0, eq
    ret
1:  mov x0, #0
    ret

// bool c_is_coll(t, a) — leaf
c_is_coll:
    cmp x0, #V_ARRAY
    b.ne 1f
    ldr x9, [x1, #ARR_FLAGS]
    ubfx x0, x9, #1, #1
    ret
1:  mov x0, #0
    ret

// bool c_is_obj(t, a) — leaf; is_object()
c_is_obj:
    cmp x0, #V_ARRAY
    b.ne 1f
    ldr x9, [x1, #ARR_FLAGS]
    tst x9, #ARRF_OBJMASK
    cset x0, ne
    ret
1:  sub x9, x0, #V_HTML             // HtmlString, tables, rows, builtin objects
    cmp x9, #(V_OBJECT - V_HTML)
    cset x0, ls
    ret

// ARR* c_arrayable(t, a, b) — getArrayableItems() as a read-only view:
// arrays and collections themselves, null → [], scalars → [v], stdClass →
// its properties, other objects → []
c_arrayable:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cmp x0, #V_ARRAY
    b.ne 1f
    mov x0, x1
    LEAVE
1:  mov x0, #1
    bl _core_arr_new
    mov x22, x0
    cmp x19, #V_NULL
    b.le 9f
    cmp x19, #V_FLOAT
    b.eq 2f
    cmp x19, #V_STR
    b.hi 9f                         // objects
2:  mov x0, x22
    mov x1, x19
    mov x2, x20
    mov x3, x21
    bl c_push
9:  mov x0, x22
    LEAVE

// ARR* c_own(t, a, b) — getArrayableItems() as a new collection
c_own:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl c_arrayable
    bl c_copy
    ldp x29, x30, [sp], #16
    ret

// (t,a,b) c_value(slot) — value($default): a closure is called
c_value:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    bl c_is_cb
    cbz x0, 1f
    ldr x0, [sp, #16]
    mov x1, #0
    bl c_calls
    b 9f
1:  ldr x9, [sp, #16]
    ldp x0, x1, [x9]
    ldr x2, [x9, #16]
    cmn x0, #1
    b.ne 9f
    mov x0, #V_NULL
9:  ldp x29, x30, [sp], #32
    ret

// ===========================================================================
//  Callbacks
// ===========================================================================

// (t,a,b) c_calls(cb_slot, n, s1, s2, s3) — call a callable with the values
// of n (≤ 3) slots
c_calls:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    mov x9, x1
    cmp x9, #1
    b.lo 1f
    ldp x10, x11, [x2]
    ldr x12, [x2, #16]
    stp x10, x11, [sp, #16]
    str x12, [sp, #32]
    cmp x9, #2
    b.lo 1f
    ldp x10, x11, [x3]
    ldr x12, [x3, #16]
    stp x10, x11, [sp, #40]
    str x12, [sp, #56]
    cmp x9, #3
    b.lo 1f
    ldp x10, x11, [x4]
    ldr x12, [x4, #16]
    stp x10, x11, [sp, #64]
    str x12, [sp, #80]
1:  mov x4, x9
    add x3, sp, #16
    ldp x9, x1, [x0]
    ldr x2, [x0, #16]
    mov x0, x9
    bl _core_val_call
    ldp x29, x30, [sp], #96
    ret

// (t,a,b) c_callvk(cb_slot, ent) — $cb($value, $key)
c_callvk:
    add x2, x1, #ENT_VAL
    add x3, x1, #ENT_KEY
    mov x1, #2
    b c_calls

// (t,a,b) c_callv(cb_slot, slot) — $cb($value)
c_callv:
    mov x2, x1
    mov x1, #1
    b c_calls

// (t,a,b) c_callself(cb_slot, ARR* self, extra_slot | 0) — $cb($this[, extra])
c_callself:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    mov x9, #V_ARRAY
    stp x9, x1, [sp, #16]
    str xzr, [sp, #32]
    mov x3, x2
    add x2, sp, #16
    mov x1, #1
    cbz x3, 1f
    mov x1, #2
1:  bl c_calls
    ldp x29, x30, [sp], #48
    ret

// bool c_truthy_call(cb_slot, ent)
c_truthy_call:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl c_callvk
    bl _core_val_truthy
    ldp x29, x30, [sp], #16
    ret

// ===========================================================================
//  data_get, valueRetriever, operatorForWhere
// ===========================================================================

// (t,a,b) c_seg(t,a,b, kt,ka,kb) — one data_get step: arrays and
// collections by key (array_key_exists), stdClass by isset(), rows by
// column; V_UNDEF when missing
c_seg:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    cmp x0, #V_ARRAY
    b.ne 5f
    ldr x19, [x1, #ARR_FLAGS]
    mov x0, x1
    mov x1, x3
    mov x2, x4
    mov x3, x5
    bl _core_arr_find
    cbz x0, 8f
    ldp x9, x1, [x0]
    ldr x2, [x0, #16]
    mov x0, x9
    tbz x19, #0, 9f                 // stdClass: isset() — null is missing
    cmp x0, #V_NULL
    b.le 8f
    b 9f
5:  cmp x0, #V_ROW
    b.ne 8f
    bl _core_val_index
    b 9f
8:  mov x0, #V_UNDEF
    mov x1, #0
    mov x2, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// (t,a,b) c_data_get(target_slot, key_slot) — data_get($target, $key)
// without a default: V_UNDEF when missing. A null key is the target; other
// keys are split at '.' (no wildcards).
//   x22..x24 the current target  x25 segment start  x26 end of the key
c_data_get:
    ENTER
    ldp x22, x23, [x0]
    ldr x24, [x0, #16]
    ldp x9, x10, [x1]
    ldr x11, [x1, #16]
    cmp x9, #V_NULL
    b.le 8f
    cmp x9, #V_INT
    b.ne 1f
    mov x0, x22
    mov x1, x23
    mov x2, x24
    mov x3, x9
    mov x4, x10
    mov x5, x11
    bl c_seg
    LEAVE
1:  mov x0, x9
    mov x1, x10
    mov x2, x11
    bl _core_val_to_str
    mov x25, x0
    add x26, x0, x1
2:  mov x27, x25                    // the segment: x25 .. x27
3:  cmp x27, x26
    b.hs 4f
    ldrb w9, [x27]
    cmp w9, #46
    b.eq 4f
    add x27, x27, #1
    b 3b
4:  mov x0, x22
    mov x1, x23
    mov x2, x24
    mov x3, #V_STR
    mov x4, x25
    sub x5, x27, x25
    bl c_seg
    mov x22, x0
    mov x23, x1
    mov x24, x2
    cmn x0, #1
    b.eq 8f
    cmp x27, x26
    b.hs 8f
    add x25, x27, #1
    b 2b
8:  mov x0, x22
    mov x1, x23
    mov x2, x24
    LEAVE

// (t,a,b) c_retr(key_slot, ent, with_key) — valueRetriever($key)($value[,
// $key]): a closure is called, anything else is a data_get path (missing →
// null)
c_retr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    str x2, [sp, #32]
    bl c_is_cb
    cbz x0, 2f
    ldp x0, x1, [sp, #16]
    ldr x9, [sp, #32]
    cbz x9, 1f
    bl c_callvk
    b 9f
1:  add x1, x1, #ENT_VAL
    bl c_callv
    b 9f
2:  ldp x9, x1, [sp, #16]
    add x0, x1, #ENT_VAL
    mov x1, x9
    bl c_data_get
    cmn x0, #1
    b.ne 9f
    mov x0, #V_NULL
    mov x1, #0
    mov x2, #0
9:  ldp x29, x30, [sp], #48
    ret

// op c_opcode(t, a, b) — an operator string's OP_* (anything else: OP_EQ,
// switch's default)
c_opcode:
    ENTER
    mov x22, #OP_EQ
    cmp x0, #V_STR
    b.ne 9f
    mov x19, x1
    mov x20, x2
    LA x21, l_c_ops
1:  ldr x0, [x21]
    cbz x0, 9f
    mov x1, x19
    mov x2, x20
    bl c_slice_is
    cbnz x0, 2f
    add x21, x21, #16
    b 1b
2:  ldr x22, [x21, #8]
9:  mov x0, x22
    LEAVE

// bool c_slice_is(cstr, ptr, len) — leaf; exact equality
c_slice_is:
1:  ldrb w9, [x0], #1
    cbz w9, 3f
    cbz x2, 4f
    ldrb w10, [x1], #1
    cmp w9, w10
    b.ne 4f
    sub x2, x2, #1
    b 1b
3:  cmp x2, #0
    cset x0, eq
    ret
4:  mov x0, #0
    ret

// void c_wp_init(wp, argv, argc) — operatorForWhere(...func_get_args()):
// a closure is used as is; else ($key) → = true, ($key, $value) → = $value,
// ($key, $op, $value)
c_wp_init:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x19, #WP_KEY]    // null key, null value
    str xzr, [x19, #WP_KEY + 16]
    stp xzr, xzr, [x19, #WP_VAL]
    str xzr, [x19, #WP_VAL + 16]
    str xzr, [x19, #WP_OP]
    cbz x21, 5f
    ldp x9, x10, [x20]
    ldr x11, [x20, #16]
    stp x9, x10, [x19, #WP_KEY]
    str x11, [x19, #WP_KEY + 16]
    mov x0, x20
    bl c_is_cb
    cbz x0, 5f
    str xzr, [x19, #WP_KIND]
    LEAVE
5:  mov x9, #1
    str x9, [x19, #WP_KIND]
    cmp x21, #2
    b.hs 6f
    mov x9, #V_BOOL                 // where($key): = true
    mov x10, #1
    stp x9, x10, [x19, #WP_VAL]
    LEAVE
6:  b.ne 7f
    ldp x9, x10, [x20, #SLOT_SIZE]  // where($key, $value)
    ldr x11, [x20, #SLOT_SIZE + 16]
    stp x9, x10, [x19, #WP_VAL]
    str x11, [x19, #WP_VAL + 16]
    LEAVE
7:  ldp x0, x1, [x20, #SLOT_SIZE]   // where($key, $op, $value)
    ldr x2, [x20, #SLOT_SIZE + 16]
    bl c_opcode
    str x0, [x19, #WP_OP]
    ldp x9, x10, [x20, #(2 * SLOT_SIZE)]
    ldr x11, [x20, #(2 * SLOT_SIZE + 16)]
    stp x9, x10, [x19, #WP_VAL]
    str x11, [x19, #WP_VAL + 16]
    LEAVE

// bool c_wp_test(wp, ent) — the predicate on one entry
//   x22..x24 retrieved  x25..x27 value
c_wp_test:
    ENTER
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #WP_KIND]
    cbnz x9, 1f
    add x0, x19, #WP_KEY
    bl c_truthy_call
    LEAVE
1:  add x0, x20, #ENT_VAL
    add x1, x19, #WP_KEY
    bl c_data_get
    cmn x0, #1
    b.ne 2f
    mov x0, #V_NULL
    mov x1, #0
    mov x2, #0
2:  mov x22, x0
    mov x23, x1
    mov x24, x2
    ldp x25, x26, [x19, #WP_VAL]
    ldr x27, [x19, #WP_VAL + 16]
    cmn x25, #1
    b.ne 3f
    mov x25, #V_NULL
3:  mov x28, #0                     // strings: is_string or Stringable
    cmp x22, #V_STR
    b.eq 31f
    cmp x22, #V_HTML
    b.ne 32f
31: add x28, x28, #1
32: cmp x25, #V_STR
    b.eq 33f
    cmp x25, #V_HTML
    b.ne 34f
33: add x28, x28, #1
34: cmp x28, #2
    b.hs 4f
    mov x0, x22                     // exactly one object: only != matches
    mov x1, x23
    bl c_is_obj
    mov x28, x0
    mov x0, x25
    mov x1, x26
    bl c_is_obj
    add x28, x28, x0
    cmp x28, #1
    b.ne 4f
    ldr x9, [x19, #WP_OP]
    cmp x9, #OP_NE
    cset x0, eq
    cmp x9, #OP_NID
    csinc x0, x0, xzr, ne
    LEAVE
4:  ldr x9, [x19, #WP_OP]
    cmp x9, #OP_NE
    b.eq 41f
    cmp x9, #OP_LT
    b.eq 42f
    cmp x9, #OP_GT
    b.eq 43f
    cmp x9, #OP_LE
    b.eq 44f
    cmp x9, #OP_GE
    b.eq 45f
    cmp x9, #OP_ID
    b.eq 46f
    cmp x9, #OP_NID
    b.eq 47f
    cmp x9, #OP_CMP
    b.eq 48f
    bl c_wp_ab                      // = and ==
    bl _core_val_loose_eq
    LEAVE
41: bl c_wp_ab
    bl _core_val_loose_eq
    eor x0, x0, #1
    LEAVE
42: bl c_wp_ab                      // r < v
    bl _core_val_compare
    cmp w0, #0
    cset x0, lt
    LEAVE
43: bl c_wp_ba                      // r > v is v < r
    bl _core_val_compare
    cmp w0, #0
    cset x0, lt
    LEAVE
44: bl c_wp_ab
    bl _core_val_compare
    cmp w0, #0
    cset x0, le
    LEAVE
45: bl c_wp_ba
    bl _core_val_compare
    cmp w0, #0
    cset x0, le
    LEAVE
46: bl c_wp_ab
    bl _core_val_strict_eq
    LEAVE
47: bl c_wp_ab
    bl _core_val_strict_eq
    eor x0, x0, #1
    LEAVE
48: bl c_wp_ab
    bl _core_val_compare
    cmp w0, #0
    cset x0, ne
    LEAVE

// leaf helpers of c_wp_test: (x0..x5) = (retrieved, value) / (value, retrieved)
c_wp_ab:
    mov x0, x22
    mov x1, x23
    mov x2, x24
    mov x3, x25
    mov x4, x26
    mov x5, x27
    ret
c_wp_ba:
    mov x0, x25
    mov x1, x26
    mov x2, x27
    mov x3, x22
    mov x4, x23
    mov x5, x24
    ret

// bool c_in(t,a,b, ARR*, strict) — in_array()
//   x19..x21 needle  x22 array  x23 strict  x24 index
c_in:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    mov x24, #0
1:  ldr x9, [x22, #ARR_COUNT]
    cmp x24, x9
    b.hs 8f
    ENTP x10, x22, x24
    add x24, x24, #1
    ldp x3, x4, [x10, #ENT_VAL]
    ldr x5, [x10, #ENT_VAL + 16]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    cbz x23, 2f
    bl _core_val_strict_eq
    b 3f
2:  bl _core_val_loose_eq
3:  cbz x0, 1b
    mov x0, #1
    LEAVE
8:  mov x0, #0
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
.p2align 2

// ===========================================================================
//  Sorting (stable, as PHP 8's sort functions)
// ===========================================================================

// ENT** c_sort(arr, cmp, ctx) — the addresses of arr's entries, sorted
// stably (bottom-up merge sort) by cmp(ctx, entA, entB): > 0 puts B first
//   x20 cmp  x21 ctx  x22 n  x23 runs  x24 the other buffer  x25 width
//   x26 run start  x19 left  x27 right  x28 out   [sp] mid, hi
c_sort:
    ENTER
    sub sp, sp, #16
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x22, [x19, #ARR_COUNT]
    lsl x0, x22, #3
    add x0, x0, #8
    bl c_alloc
    mov x23, x0
    lsl x0, x22, #3
    add x0, x0, #8
    bl c_alloc
    mov x24, x0
    ldr x9, [x19, #ARR_ENTRIES]
    mov x10, #0
1:  cmp x10, x22
    b.hs 2f
    mov x11, #ENT_SIZE
    madd x12, x10, x11, x9
    str x12, [x23, x10, lsl #3]
    add x10, x10, #1
    b 1b
2:  mov x25, #1
3:  cmp x25, x22
    b.hs 90f
    mov x26, #0
4:  cmp x26, x22
    b.hs 8f
    add x9, x26, x25
    cmp x9, x22
    csel x9, x22, x9, hi
    add x10, x26, x25, lsl #1
    cmp x10, x22
    csel x10, x22, x10, hi
    stp x9, x10, [sp]
    mov x19, x26
    mov x27, x9
    mov x28, x26
5:  ldp x9, x10, [sp]
    cmp x19, x9
    b.hs 6f                         // left run used up
    cmp x27, x10
    b.hs 7f                         // right run used up
    mov x0, x21
    ldr x1, [x23, x19, lsl #3]
    ldr x2, [x23, x27, lsl #3]
    blr x20
    cmp x0, #0
    b.gt 6f
7:  ldr x9, [sp]
    cmp x19, x9
    b.hs 79f
    ldr x11, [x23, x19, lsl #3]
    str x11, [x24, x28, lsl #3]
    add x19, x19, #1
    add x28, x28, #1
    b 5b
6:  ldr x10, [sp, #8]
    cmp x27, x10
    b.hs 79f
    ldr x11, [x23, x27, lsl #3]
    str x11, [x24, x28, lsl #3]
    add x27, x27, #1
    add x28, x28, #1
    b 5b
79: ldr x26, [sp, #8]
    b 4b
8:  mov x9, x23
    mov x23, x24
    mov x24, x9
    lsl x25, x25, #1
    b 3b
90: mov x0, x23
    add sp, sp, #16
    LEAVE

// ptr c_alloc(n) — arena memory (never 0: the error is set instead and a
// scratch buffer returned, as val_alloc)
c_alloc:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    bl _core_arena_alloc
    cbnz x0, 9f
    LSTR x0, "Out of memory"
    bl _core_val_set_error
    TLA x0, T_val_trash
9:  ldp x29, x30, [sp], #32
    ret

// comparators: (ctx, entA, entB) → int
// values (ctx 1: descending, as arsort: ties keep their order)
c_cmp_val:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    ldp x9, x10, [x1, #ENT_VAL]
    ldr x11, [x1, #ENT_VAL + 16]
    ldp x3, x4, [x2, #ENT_VAL]
    ldr x5, [x2, #ENT_VAL + 16]
    b 1f
// keys (ctx 1: descending)
c_cmp_key:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    ldp x9, x10, [x1, #ENT_KEY]
    ldr x11, [x1, #ENT_KEY + 16]
    ldp x3, x4, [x2, #ENT_KEY]
    ldr x5, [x2, #ENT_KEY + 16]
1:  mov x0, x9
    mov x1, x10
    mov x2, x11
    bl _core_val_compare
    sxtw x0, w0
    ldr x9, [sp, #16]
    cbz x9, 2f
    neg x0, x0
2:  ldp x29, x30, [sp], #32
    ret

// a user comparator (ctx = its slot): (int) $cb($a, $b)
c_cmp_user:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    add x3, x2, #ENT_VAL
    add x2, x1, #ENT_VAL
    mov x1, #2
    bl c_calls
    bl _core_val_to_int
    ldp x29, x30, [sp], #16
    ret

// ARR* c_from_ptrs(ptrs, n) — a collection of the entries, keys kept
c_from_ptrs:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x0, x1
    bl c_new
    mov x21, x0
    mov x22, #0
1:  cmp x22, x20
    b.hs 9f
    ldr x1, [x19, x22, lsl #3]
    mov x0, x21
    mov x2, #1
    bl c_put_ent
    add x22, x22, #1
    b 1b
9:  mov x0, x21
    LEAVE

// ARR* c_sorted(arr, cmp, ctx) — a collection of arr's entries in sorted order
c_sorted:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    bl c_sort
    ldr x9, [sp, #16]
    ldr x1, [x9, #ARR_COUNT]
    bl c_from_ptrs
    ldp x29, x30, [sp], #32
    ret

// ===========================================================================
//  Entry points
// ===========================================================================

// (t,a,b) _collections_method(recv_slot, name_ptr, name_len, argv, argc)
FN _collections_method
    ENTER
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    LA x24, l_c_methods
1:  ldr x2, [x24]
    cbz x2, 8f
    mov x0, x20
    mov x1, x21
    bl c_ieq
    cbnz x0, 2f
    add x24, x24, #16
    b 1b
2:  ldr x9, [x24, #8]
    mov x0, x19
    mov x1, x22
    mov x2, x23
    blr x9
    LEAVE
8:  LA x0, l_c_badm1                // BadMethodCallException
    mov x1, x20
    mov x2, x21
    LA x3, l_c_badm2
    bl c_msg
    mov x1, x0
    LA x0, l_c_bad
    bl _core_val_throw
    RET_NULL

// (t,a,b) _collections_prop(t,a,b, name_ptr, name_len) — Collection::__get: the
// higher-order proxies are not provided, so every property throws
FN _collections_prop
    ENTER
    LA x0, l_c_prop1
    mov x1, x3
    mov x2, x4
    LA x3, l_c_prop2
    bl c_msg
    mov x1, x0
    LA x0, l_c_exc
    bl _core_val_throw
    RET_NULL

// (ptr, len) _collections_to_str(t,a,b) — __toString: toJson()
FN _collections_to_str
    b _core_val_json

// (t,a,b) _collections_construct(argv, argc) — new Collection($items = [])
FN _collections_construct
    ENTER
    cbz x1, 1f
    ldp x9, x1, [x0]
    ldr x2, [x0, #16]
    mov x0, x9
    bl c_own
    RET_ARR x0
1:  mov x0, #0
    bl c_new
    RET_ARR x0

FN _collections_fn_collect
    b _collections_construct
FN _collections_fn_make
    b _collections_construct

FN _collections_fn_empty
    ENTER
    mov x0, #0
    bl c_new
    RET_ARR x0

// Collection::wrap($value): a collection's items, an array, [] for null,
// else [$value]
FN _collections_fn_wrap
    ENTER
    mov x24, x0
    mov x25, x1
    mov x0, #0
    bl c_new
    mov x19, x0
    cbz x25, 9f
    ldp x20, x21, [x24]
    ldr x22, [x24, #16]
    cmp x20, #V_NULL
    b.le 9f
    cmp x20, #V_ARRAY
    b.ne 2f
    ldr x9, [x21, #ARR_FLAGS]
    tbnz x9, #0, 2f                 // stdClass: not an array
    mov x0, x21
    bl c_copy
    RET_ARR x0
2:  mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl c_push
9:  RET_ARR x19

// Collection::range($from, $to, $step = 1) — range()
FN _collections_fn_range
    ENTER
    mov x2, x0                      // range() (Lang), through the helpers
    mov x3, x1
    LSTR x0, "range"
    mov x1, #5
    bl _core_call_function
    cmp x0, #V_ARRAY
    b.ne 9f
    ldr x9, [x1, #ARR_FLAGS]
    orr x9, x9, #ARRF_COLL
    str x9, [x1, #ARR_FLAGS]
9:  LEAVE

// Collection::times($number, $callback = null) — 1..n, mapped by the
// callback ($number, $index)
FN _collections_fn_times
    ENTER
    mov x19, x0
    mov x20, x1
    mov x0, #0
    bl c_new
    mov x21, x0
    cbz x20, 9f
    ldp x0, x1, [x19]
    ldr x2, [x19, #16]
    bl _core_val_to_int
    mov x22, x0
    mov x23, #1
1:  cmp x23, x22
    b.gt 9f
    mov x0, x21
    mov x1, #V_INT
    mov x2, x23
    mov x3, #0
    bl c_push
    add x23, x23, #1
    b 1b
9:  cmp x20, #2
    b.lo 10f
    ldr x9, [x19, #SLOT_SIZE]
    cmp x9, #V_NULL
    b.le 10f
    mov x0, x21                     // ->map($callback)
    add x1, x19, #SLOT_SIZE
    bl c_map
    mov x21, x0
10: RET_ARR x21

// cstr c_msg(cstr1, ptr, len, cstr2) — cstr1 . slice . cstr2 in the arena
c_msg:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    bl _core_str_len
    mov x23, x0
    mov x0, x22
    bl _core_str_len
    add x0, x0, x23
    add x0, x0, x21
    add x0, x0, #1
    bl c_alloc
    mov x24, x0
    mov x1, x19
    bl _core_buf_cstr
    mov x1, x20
    mov x2, x21
    bl _core_mem_copy
    mov x1, x22
    bl _core_buf_cstr
    strb wzr, [x0]
    mov x0, x24
    LEAVE

// bool c_ieq(ptr, len, lower_cstr) — leaf; ASCII case-insensitive
c_ieq:
1:  ldrb w4, [x2], #1
    cbz w4, 3f
    cbz x1, 4f
    ldrb w3, [x0], #1
    sub w5, w3, #65
    cmp w5, #25
    add w6, w3, #32
    csel w3, w6, w3, ls
    cmp w3, w4
    b.ne 4f
    sub x1, x1, #1
    b 1b
3:  cmp x1, #0
    cset x0, eq
    ret
4:  mov x0, #0
    ret

// ===========================================================================
//  Generic loops
// ===========================================================================

// ARR* c_map(arr, cb_slot) — Arr::map: keys kept, $cb($value, $key) (a
// function named by a string gets only the value: Laravel retries
// array_map with one array after the ArgumentCountError)
c_map:
    ENTER
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #ARR_COUNT]
    bl c_new
    mov x21, x0
    mov x22, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x22, x9
    b.hs 9f
    ENTP x23, x19, x22
    add x22, x22, #1
    ldr x9, [x20]
    mov x0, x20
    cmp x9, #V_STR
    b.ne 2f
    add x1, x23, #ENT_VAL
    bl c_callv
    b 3f
2:  mov x1, x23
    bl c_callvk
3:  mov x4, x0
    mov x5, x1
    mov x6, x2
    TLDG x9, T_val_error
    cbnz x9, 9f
    mov x0, x21
    ldp x1, x2, [x23, #ENT_KEY]
    ldr x3, [x23, #ENT_KEY + 16]
    bl c_set
    b 1b
9:  mov x0, x21
    LEAVE

// ARR* c_filter(arr, pred, ctx, negate) — the entries (keys kept) for
// which pred(ctx, ent) is true (false when negate)
c_filter:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x0, #0
    bl c_new
    mov x23, x0
    mov x24, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 9f
    ENTP x25, x19, x24
    add x24, x24, #1
    mov x0, x21
    mov x1, x25
    blr x20
    cmp x0, #0
    cset x0, ne
    eor x0, x0, x22
    TLDG x9, T_val_error
    cbnz x9, 9f
    cbz x0, 1b
    mov x0, x23
    mov x1, x25
    mov x2, #1
    bl c_put_ent
    b 1b
9:  mov x0, x23
    LEAVE

// predicates: (ctx, ent) → bool
p_truthy:
    mov x9, x1
    ldp x0, x1, [x9, #ENT_VAL]
    ldr x2, [x9, #ENT_VAL + 16]
    b _core_val_truthy
p_cb:
    b c_truthy_call
p_wp:
    b c_wp_test
p_looseeq:                          // $value == ctx-slot
    mov x9, x0
    ldp x0, x2, [x1, #ENT_VAL]
    mov x10, x1
    mov x1, x2
    ldr x2, [x10, #ENT_VAL + 16]
    ldp x3, x4, [x9]
    ldr x5, [x9, #16]
    b _core_val_loose_eq
// in_array(data_get($item, key), values, strict): ctx = [key slot, ARR*, strict]
p_in:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    mov x9, x0
    add x0, x1, #ENT_VAL
    mov x1, x9
    bl c_data_get
    cmn x0, #1
    b.ne 1f
    mov x0, #V_NULL
1:  ldr x9, [sp, #16]
    ldr x3, [x9, #SLOT_SIZE]
    ldr x4, [x9, #SLOT_SIZE + 8]
    bl c_in
    ldp x29, x30, [sp], #32
    ret

// bool c_any(arr, pred, ctx) — some entry satisfies pred
c_any:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x22, x9
    b.hs 8f
    ENTP x1, x19, x22
    add x22, x22, #1
    mov x0, x21
    blr x20
    TLDG x9, T_val_error
    cbnz x9, 8f
    cbz x0, 1b
    mov x0, #1
    LEAVE
8:  mov x0, #0
    LEAVE

// ARR* c_slice(arr, offset, length, has_length) — array_slice(…, true)
c_slice:
    ENTER
    mov x19, x0
    ldr x22, [x19, #ARR_COUNT]
    cmp x1, x22
    b.gt 8f
    cmp x1, #0
    b.ge 1f
    adds x1, x1, x22
    csel x1, xzr, x1, mi
1:  sub x9, x22, x1                 // what is left
    cbz x3, 3f
    cmp x2, #0
    b.ge 2f
    add x2, x9, x2
    b 4f
2:  cmp x2, x9
    csel x2, x9, x2, gt
    b 4f
3:  mov x2, x9
4:  mov x20, x1
    add x21, x1, x2
    cmp x2, #0
    b.le 8f
    mov x0, x2
    bl c_new
    mov x23, x0
5:  cmp x20, x21
    b.hs 9f
    ENTP x1, x19, x20
    add x20, x20, #1
    mov x0, x23
    mov x2, #1
    bl c_put_ent
    b 5b
8:  mov x0, #0
    bl c_new
    LEAVE
9:  mov x0, x23
    LEAVE

// (ptr, len) c_join(list, glue_ptr, glue_len) — implode()
c_join:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x22, [x19, #ARR_COUNT]
    lsl x0, x22, #4                 // the parts' (ptr, len)
    add x0, x0, #16
    bl c_alloc
    mov x23, x0
    mov x24, #0
    mov x25, #0                     // total length
1:  cmp x24, x22
    b.hs 2f
    ENTP x10, x19, x24
    ldp x0, x1, [x10, #ENT_VAL]
    ldr x2, [x10, #ENT_VAL + 16]
    bl _core_val_to_str
    add x9, x23, x24, lsl #4
    stp x0, x1, [x9]
    add x25, x25, x1
    cbz x24, 11f
    add x25, x25, x21
11: add x24, x24, #1
    b 1b
2:  add x0, x25, #1
    bl c_alloc
    mov x26, x0
    mov x27, x0
    mov x24, #0
3:  cmp x24, x22
    b.hs 9f
    cbz x24, 4f
    mov x0, x27
    mov x1, x20
    mov x2, x21
    bl _core_mem_copy
    mov x27, x0
4:  add x9, x23, x24, lsl #4
    ldp x1, x2, [x9]
    mov x0, x27
    bl _core_mem_copy
    mov x27, x0
    add x24, x24, #1
    b 3b
9:  mov x0, x26
    mov x1, x25
    LEAVE

// void c_merge_into(dst, src) — array_merge's step: int keys renumbered,
// string keys set (overwritten in place)
c_merge_into:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x21, #0
1:  ldr x9, [x20, #ARR_COUNT]
    cmp x21, x9
    b.hs 9f
    ENTP x1, x20, x21
    add x21, x21, #1
    mov x0, x19
    mov x2, #0
    bl c_put_ent
    b 1b
9:  LEAVE

// ARR* c_collapse(arr) — Arr::collapse: the items that are collections or
// arrays, merged
c_collapse:
    ENTER
    mov x19, x0
    mov x0, #0
    bl c_new
    mov x20, x0
    mov x21, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x21, x9
    b.hs 9f
    ENTP x10, x19, x21
    add x21, x21, #1
    ldp x9, x1, [x10, #ENT_VAL]
    cmp x9, #V_ARRAY
    b.ne 1b
    ldr x9, [x1, #ARR_FLAGS]
    tbnz x9, #0, 1b                 // stdClass
    mov x0, x20
    bl c_merge_into
    b 1b
9:  mov x0, x20
    LEAVE

// void c_flatten(dst, src, depth) — Arr::flatten (depth ≤ 0: all the way)
c_flatten:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
1:  ldr x9, [x20, #ARR_COUNT]
    cmp x22, x9
    b.hs 9f
    ENTP x23, x20, x22
    add x22, x22, #1
    ldp x9, x10, [x23, #ENT_VAL]
    cmp x9, #V_ARRAY
    b.ne 5f
    ldr x11, [x10, #ARR_FLAGS]
    tbnz x11, #0, 5f                // stdClass is not an array
    cmp x21, #1
    b.ne 3f
    mov x24, #0                     // depth 1: the array's values
2:  ldr x9, [x10, #ARR_COUNT]
    cmp x24, x9
    b.hs 1b
    ENTP x11, x10, x24
    add x24, x24, #1
    str x10, [sp, #-16]!
    mov x0, x19
    ldp x1, x2, [x11, #ENT_VAL]
    ldr x3, [x11, #ENT_VAL + 16]
    bl c_push
    ldr x10, [sp], #16
    b 2b
3:  mov x0, x19
    mov x1, x10
    sub x2, x21, #1
    bl c_flatten
    b 1b
5:  mov x0, x19
    ldp x1, x2, [x23, #ENT_VAL]
    ldr x3, [x23, #ENT_VAL + 16]
    bl c_push
    b 1b
9:  LEAVE

// ARR* c_keys_arg(argv, argc) — $keys = is_array($key) ? $key :
// func_get_args() (a collection counts as its items)
c_keys_arg:
    ENTER
    mov x19, x0
    mov x20, x1
    cbz x20, 2f
    ldp x9, x10, [x19]
    cmp x9, #V_ARRAY
    b.ne 2f
    ldr x11, [x10, #ARR_FLAGS]
    tbnz x11, #0, 2f
    mov x0, x10
    LEAVE
2:  mov x0, x20
    bl _core_arr_new
    mov x21, x0
    mov x22, #0
3:  cmp x22, x20
    b.hs 9f
    mov x9, #SLOT_SIZE
    madd x1, x22, x9, x19
    mov x0, x21
    bl c_push_slot
    add x22, x22, #1
    b 3b
9:  mov x0, x21
    LEAVE

// ARR* c_toarray(arr) — toArray(): a plain copy whose collection items are
// converted too
c_toarray:
    ENTER
    bl c_plain
    mov x19, x0
    mov x20, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x20, x9
    b.hs 9f
    ENTP x21, x19, x20
    add x20, x20, #1
    ldp x0, x1, [x21, #ENT_VAL]
    bl c_is_coll
    cbz x0, 1b
    ldr x0, [x21, #ENT_VAL + 8]
    bl c_toarray
    str x0, [x21, #ENT_VAL + 8]
    b 1b
9:  mov x0, x19
    LEAVE

// (t,a,b) c_argdef(argv, argc, i) — value(argument i) (a closure is
// called), null when absent
c_argdef:
    cmp x1, x2
    b.ls 1f
    mov x9, #SLOT_SIZE
    madd x0, x2, x9, x0
    b c_value
1:  mov x0, #V_NULL
    mov x1, #0
    mov x2, #0
    ret

// bool c_arg_null(argv, argc, i) — leaf; argument i absent or null
c_arg_null:
    cmp x1, x2
    b.ls 1f
    mov x9, #SLOT_SIZE
    mul x9, x2, x9
    ldr x9, [x0, x9]
    cmp x9, #V_NULL
    cset x0, le
    ret
1:  mov x0, #1
    ret

// ===========================================================================
//  Methods — basics
// ===========================================================================
CM cm_all
    mov x0, x19
    bl c_plain
    RET_ARR x0

CM cm_toarray
    mov x0, x19
    bl c_toarray
    RET_ARR x0

CM cm_tojson
    mov x0, #V_ARRAY
    mov x1, x19
    mov x2, #0
    bl _core_val_json
    mov x2, x1
    mov x1, x0
    mov x0, #V_STR
    LEAVE

CM cm_collect
    mov x0, x19
    bl c_copy
    RET_ARR x0

CM cm_count
    ldr x0, [x19, #ARR_COUNT]
    RET_INT x0

CM cm_isempty
    ldr x0, [x19, #ARR_COUNT]
    cmp x0, #0
    cset x0, eq
    RET_BOOL x0

CM cm_isnotempty
    ldr x0, [x19, #ARR_COUNT]
    RET_BOOL x0

CM cm_keys
    ldr x0, [x19, #ARR_COUNT]
    bl c_new
    mov x22, x0
    mov x23, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x23, x9
    b.hs 9f
    ENTP x1, x19, x23
    add x23, x23, #1
    mov x0, x22
    bl c_push_slot
    b 1b
9:  RET_ARR x22

CM cm_values
    ldr x0, [x19, #ARR_COUNT]
    bl c_new
    mov x22, x0
    mov x23, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x23, x9
    b.hs 9f
    ENTP x1, x19, x23
    add x23, x23, #1
    add x1, x1, #ENT_VAL
    mov x0, x22
    bl c_push_slot
    b 1b
9:  RET_ARR x22

// first($callback = null, $default = null)
CM cm_first
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_arg_null
    cbz x0, 5f
    ldr x9, [x19, #ARR_COUNT]
    cbz x9, 8f
    ldr x10, [x19, #ARR_ENTRIES]
    ldp x0, x1, [x10, #ENT_VAL]
    ldr x2, [x10, #ENT_VAL + 16]
    LEAVE
5:  mov x22, #0
6:  ldr x9, [x19, #ARR_COUNT]
    cmp x22, x9
    b.hs 8f
    ENTP x23, x19, x22
    add x22, x22, #1
    mov x0, x20
    mov x1, x23
    bl c_truthy_call
    TLDG x9, T_val_error
    cbnz x9, 8f
    cbz x0, 6b
    ldp x0, x1, [x23, #ENT_VAL]
    ldr x2, [x23, #ENT_VAL + 16]
    LEAVE
8:  mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argdef
    LEAVE

// last($callback = null, $default = null)
CM cm_last
    ldr x22, [x19, #ARR_COUNT]
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_arg_null
    cbz x0, 5f
    cbz x22, 8f
    sub x22, x22, #1
    ENTP x10, x19, x22
    ldp x0, x1, [x10, #ENT_VAL]
    ldr x2, [x10, #ENT_VAL + 16]
    LEAVE
5:  cbz x22, 8f
    sub x22, x22, #1
    ENTP x23, x19, x22
    mov x0, x20
    mov x1, x23
    bl c_truthy_call
    TLDG x9, T_val_error
    cbnz x9, 8f
    cbz x0, 5b
    ldp x0, x1, [x23, #ENT_VAL]
    ldr x2, [x23, #ENT_VAL + 16]
    LEAVE
8:  mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argdef
    LEAVE

// get($key, $default = null)
CM cm_get
    NOARG 0, 8f
    mov x0, x19
    ldp x1, x2, [x20]
    ldr x3, [x20, #16]
    bl _core_arr_find
    cbz x0, 8f
    ldp x9, x1, [x0]
    ldr x2, [x0, #16]
    mov x0, x9
    LEAVE
8:  mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argdef
    LEAVE

// has($key) / hasAny($key): array_key_exists for every / some key
CM cm_has
    mov x23, #1
    b 1f
CM cm_hasany
    mov x23, #0
    ldr x9, [x19, #ARR_COUNT]
    cbz x9, 7f
1:  mov x0, x20
    mov x1, x21
    bl c_keys_arg
    mov x22, x0
    mov x24, #0
2:  ldr x9, [x22, #ARR_COUNT]
    cmp x24, x9
    b.hs 6f
    ENTP x10, x22, x24
    add x24, x24, #1
    mov x0, x19
    ldp x1, x2, [x10, #ENT_VAL]
    ldr x3, [x10, #ENT_VAL + 16]
    bl _core_arr_find
    cmp x0, #0
    cset x0, ne
    cmp x0, x23
    b.eq 2b
    RET_BOOL x0                     // has: a missing key / hasAny: a found one
6:  RET_BOOL x23
7:  mov x0, #0
    RET_BOOL x0

CM cm_map
    NOARG 0, 9f
    mov x0, x19
    mov x1, x20
    bl c_map
    RET_ARR x0
9:  RET_NULL

// mapWithKeys($callback): each result array's pairs
CM cm_mapwithkeys
    NOARG 0, 9f
    mov x0, #0
    bl c_new
    mov x22, x0
    mov x23, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x23, x9
    b.hs 8f
    ENTP x1, x19, x23
    add x23, x23, #1
    mov x0, x20
    bl c_callvk
    TLDG x9, T_val_error
    cbnz x9, 8f
    cmp x0, #V_ARRAY
    b.ne 1b
    mov x24, x1
    mov x25, #0
2:  ldr x9, [x24, #ARR_COUNT]
    cmp x25, x9
    b.hs 1b
    ENTP x1, x24, x25
    add x25, x25, #1
    mov x0, x22
    mov x2, #1
    bl c_put_ent
    b 2b
8:  RET_ARR x22
9:  RET_NULL

// filter($callback = null)
CM cm_filter
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_arg_null
    mov x3, #0
    cbz x0, 1f
    mov x0, x19
    adr x1, p_truthy
    mov x2, #0
    bl c_filter
    RET_ARR x0
1:  mov x0, x19
    adr x1, p_cb
    mov x2, x20
    bl c_filter
    RET_ARR x0

// reject($callback = true): a callable removes what it accepts; a value
// removes the items == to it
CM cm_reject
    sub sp, sp, #32
    mov x9, #V_BOOL                 // the default: true
    mov x10, #1
    stp x9, x10, [sp]
    str xzr, [sp, #16]
    mov x22, sp
    cbz x21, 1f
    mov x22, x20
1:  mov x0, x22
    bl c_is_cb
    adr x1, p_looseeq
    cbz x0, 2f
    adr x1, p_cb
2:  mov x0, x19
    mov x2, x22
    mov x3, #1
    bl c_filter
    add sp, sp, #32
    RET_ARR x0

// each($callback): stops when the callback returns false
CM cm_each
    NOARG 0, 9f
    mov x22, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x22, x9
    b.hs 9f
    ENTP x1, x19, x22
    add x22, x22, #1
    mov x0, x20
    bl c_callvk
    TLDG x9, T_val_error
    cbnz x9, 9f
    cmp x0, #V_BOOL
    b.ne 1b
    cbnz x1, 1b
9:  RET_ARR x19

SECTION_CONST
.p2align 3
l_c_nullslot: .quad 0, 0, 0         /* a null argument */
SECTION_TEXT
.p2align 2

// slot c_argp(argv, argc, i) — leaf; argument i's slot, or a null slot
c_argp:
    cmp x1, x2
    b.ls 1f
    mov x9, #SLOT_SIZE
    madd x0, x2, x9, x0
    ret
1:  LA x0, l_c_nullslot
    ret

// bool c_argtrue(argv, argc, i) — argument i present and truthy
c_argtrue:
    cmp x1, x2
    b.ls 1f
    mov x9, #SLOT_SIZE
    madd x9, x2, x9, x0
    ldp x0, x1, [x9]
    ldr x2, [x9, #16]
    b _core_val_truthy
1:  mov x0, #0
    ret

// int c_argint(argv, argc, i, default)
c_argint:
    cmp x1, x2
    b.ls 1f
    mov x9, #SLOT_SIZE
    madd x9, x2, x9, x0
    ldp x0, x1, [x9]
    ldr x2, [x9, #16]
    b _core_val_to_int
1:  mov x0, x3
    ret

// ===========================================================================
//  Methods — retrieval, where
// ===========================================================================

// pluck($value, $key = null)
CM cm_pluck
    mov x0, #0
    bl c_new
    mov x22, x0
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_argp
    mov x25, x0                     // the value path
    mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_arg_null
    mov x26, x0                     // 1: no key
    mov x23, #0
    sub sp, sp, #32
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x23, x9
    b.hs 9f
    ENTP x24, x19, x23
    add x23, x23, #1
    mov x0, x25
    mov x1, x24
    mov x2, #0
    bl c_retr
    stp x0, x1, [sp]
    str x2, [sp, #16]
    TLDG x9, T_val_error
    cbnz x9, 9f
    cbz x26, 2f
    mov x0, x22
    mov x1, sp
    bl c_push_slot
    b 1b
2:  add x0, x20, #SLOT_SIZE         // its key
    mov x1, x24
    mov x2, #0
    bl c_retr
    ldp x4, x5, [sp]
    ldr x6, [sp, #16]
    mov x3, x2
    mov x2, x1
    mov x1, x0
    mov x0, x22
    bl c_set
    b 1b
9:  add sp, sp, #32
    RET_ARR x22

CM cm_where
    sub sp, sp, #WP_SIZE
    mov x0, sp
    mov x1, x20
    mov x2, x21
    bl c_wp_init
    mov x0, x19
    adr x1, p_wp
    mov x2, sp
    mov x3, #0
    bl c_filter
    add sp, sp, #WP_SIZE
    RET_ARR x0

// ARR* c_where_kov(arr, key_slot | 0, op, value_slot | 0) — where($key,
// $op, $value) with the record built directly
c_where_kov:
    ENTER
    sub sp, sp, #WP_SIZE
    mov x19, x0
    mov x9, #1
    stp x9, x2, [sp, #WP_KIND]
    stp xzr, xzr, [sp, #WP_KEY]
    str xzr, [sp, #WP_KEY + 16]
    stp xzr, xzr, [sp, #WP_VAL]
    str xzr, [sp, #WP_VAL + 16]
    cbz x1, 1f
    ldp x9, x10, [x1]
    ldr x11, [x1, #16]
    stp x9, x10, [sp, #WP_KEY]
    str x11, [sp, #WP_KEY + 16]
1:  cbz x3, 2f
    ldp x9, x10, [x3]
    ldr x11, [x3, #16]
    stp x9, x10, [sp, #WP_VAL]
    str x11, [sp, #WP_VAL + 16]
2:  mov x0, x19
    adr x1, p_wp
    mov x2, sp
    mov x3, #0
    bl c_filter
    add sp, sp, #WP_SIZE
    LEAVE

// whereStrict($key, $value)
CM cm_wherestrict
    mov x0, x19
    mov x1, x20
    mov x2, #OP_ID
    add x3, x20, #SLOT_SIZE
    cmp x21, #2
    b.hs 1f
    mov x3, #0
1:  bl c_where_kov
    RET_ARR x0

// whereNull($key = null) / whereNotNull($key = null)
CM cm_wherenull
    mov x2, #OP_ID
    b 1f
CM cm_wherenotnull
    mov x2, #OP_NID
1:  mov x0, x19
    mov x1, x20
    cbnz x21, 2f
    mov x1, #0
2:  mov x3, #0
    bl c_where_kov
    RET_ARR x0

// whereIn($key, $values, $strict = false) and its variants
//   [sp] ctx: key slot, ARR* values, strict
CM cm_wherein
    mov x22, #0                     // negate
    mov x23, #2                     // strict: from argument 2
    b 1f
CM cm_whereinstrict
    mov x22, #0
    mov x23, #-1                    // always strict
    b 1f
CM cm_wherenotin
    mov x22, #1
    mov x23, #2
    b 1f
CM cm_wherenotinstrict
    mov x22, #1
    mov x23, #-1
1:  sub sp, sp, #48
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_argp
    ldp x9, x10, [x0]
    ldr x11, [x0, #16]
    stp x9, x10, [sp]
    str x11, [sp, #16]
    mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argp
    ldp x9, x1, [x0]
    ldr x2, [x0, #16]
    mov x0, x9
    bl c_arrayable
    str x0, [sp, #24]
    mov x0, #1
    tbnz x23, #63, 2f
    mov x0, x20
    mov x1, x21
    mov x2, x23
    bl c_argtrue
2:  str x0, [sp, #32]
    mov x0, x19
    adr x1, p_in
    mov x2, sp
    mov x3, x22
    bl c_filter
    add sp, sp, #48
    RET_ARR x0

// firstWhere($key, $operator = null, $value = null)
CM cm_firstwhere
    sub sp, sp, #WP_SIZE
    mov x0, sp
    mov x1, x20
    mov x2, x21
    bl c_wp_init
    mov x22, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x22, x9
    b.hs 8f
    ENTP x23, x19, x22
    add x22, x22, #1
    mov x0, sp
    mov x1, x23
    bl c_wp_test
    TLDG x9, T_val_error
    cbnz x9, 8f
    cbz x0, 1b
    add sp, sp, #WP_SIZE
    ldp x0, x1, [x23, #ENT_VAL]
    ldr x2, [x23, #ENT_VAL + 16]
    LEAVE
8:  add sp, sp, #WP_SIZE
    RET_NULL

// ===========================================================================
//  Methods — ordering
// ===========================================================================

// ARR* c_sortby(arr, key_slot, desc) — sortBy: the retrieved values
// ($callback($value, $key) or a data_get path) sorted (asort / arsort),
// the items in that order, keys kept
c_sortby:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x0, [x19, #ARR_COUNT]
    bl _core_arr_new
    mov x22, x0
    mov x23, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x23, x9
    b.hs 2f
    ENTP x24, x19, x23
    add x23, x23, #1
    mov x0, x20
    mov x1, x24
    mov x2, #1
    bl c_retr
    mov x4, x0
    mov x5, x1
    mov x6, x2
    mov x0, x22
    ldp x1, x2, [x24, #ENT_KEY]
    ldr x3, [x24, #ENT_KEY + 16]
    bl c_set
    TLDG x9, T_val_error
    cbz x9, 1b
2:  mov x0, x22
    adr x1, c_cmp_val
    mov x2, x21
    bl c_sort
    mov x23, x0
    ldr x24, [x22, #ARR_COUNT]
    mov x0, x24
    bl c_new
    mov x25, x0
    mov x26, #0
    ldr x27, [x22, #ARR_ENTRIES]
3:  cmp x26, x24
    b.hs 9f
    ldr x9, [x23, x26, lsl #3]
    add x26, x26, #1
    sub x9, x9, x27
    mov x10, #ENT_SIZE
    udiv x11, x9, x10               // the item's index
    ENTP x1, x19, x11
    mov x0, x25
    mov x2, #1
    bl c_put_ent
    b 3b
9:  mov x0, x25
    LEAVE

// sortBy($callback, $options = SORT_REGULAR, $descending = false)
CM cm_sortby
    mov x0, x20
    mov x1, x21
    mov x2, #2
    bl c_argtrue
    mov x22, x0
    b 1f
CM cm_sortbydesc
    mov x22, #1
1:  mov x0, x20                     // an array of comparisons (sortByMany)
    bl c_is_cb
    cbnz x0, 2f
    ldp x9, x10, [x20]
    cmp x9, #V_ARRAY
    b.ne 2f
    ldr x9, [x10, #ARR_FLAGS]
    tst x9, #ARRF_OBJMASK
    b.ne 2f
    LSTR x0, "sortBy() with several comparisons is not supported"
    bl _core_val_set_error
    RET_NULL
2:  mov x0, x19
    mov x1, x20
    cbnz x21, 3f
    LA x1, l_c_nullslot
3:  mov x2, x22
    bl c_sortby
    RET_ARR x0

// sortKeys($options = SORT_REGULAR, $descending = false) / sortKeysDesc()
CM cm_sortkeys
    mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argtrue
    mov x2, x0
    b 1f
CM cm_sortkeysdesc
    mov x2, #1
1:  mov x0, x19
    adr x1, c_cmp_key
    bl c_sorted
    RET_ARR x0

// sort($callback = null): uasort with a callable, else asort
CM cm_sort
    cbz x21, 1f
    mov x0, x20
    bl c_is_cb
    cbz x0, 1f
    mov x0, x19
    adr x1, c_cmp_user
    mov x2, x20
    bl c_sorted
    RET_ARR x0
1:  mov x0, x19
    adr x1, c_cmp_val
    mov x2, #0
    bl c_sorted
    RET_ARR x0

CM cm_sortdesc
    mov x0, x19
    adr x1, c_cmp_val
    mov x2, #1
    bl c_sorted
    RET_ARR x0

CM cm_reverse
    ldr x22, [x19, #ARR_COUNT]
    mov x0, x22
    bl c_new
    mov x23, x0
1:  cbz x22, 9f
    sub x22, x22, #1
    ENTP x1, x19, x22
    mov x0, x23
    mov x2, #1
    bl c_put_ent
    b 1b
9:  RET_ARR x23

// unique($key = null, $strict = false) / uniqueStrict($key = null)
CM cm_unique
    mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argtrue
    mov x22, x0
    b 1f
CM cm_uniquestrict
    mov x22, #1
1:  mov x0, #0
    bl c_new
    mov x23, x0                     // the result
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_arg_null
    cbz x0, 20f
    cbnz x22, 20f
    mov x24, #0                     // array_unique(SORT_REGULAR): the first of
10: ldr x9, [x19, #ARR_COUNT]       // each group of equal values stays
    cmp x24, x9
    b.hs 90f
    ENTP x25, x19, x24
    add x24, x24, #1
    mov x26, #0
11: ldr x9, [x23, #ARR_COUNT]
    cmp x26, x9
    b.hs 12f
    ENTP x10, x23, x26
    add x26, x26, #1
    ldp x0, x1, [x25, #ENT_VAL]
    ldr x2, [x25, #ENT_VAL + 16]
    ldp x3, x4, [x10, #ENT_VAL]
    ldr x5, [x10, #ENT_VAL + 16]
    bl _core_val_compare
    cbnz w0, 11b
    b 10b                           // a duplicate
12: mov x0, x23
    mov x1, x25
    mov x2, #1
    bl c_put_ent
    b 10b
20: mov x0, #0                      // by a key / strictly: in_array($id, $exists)
    bl _core_arr_new
    mov x26, x0
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_argp
    mov x27, x0
    mov x24, #0
21: ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 90f
    ENTP x25, x19, x24
    add x24, x24, #1
    mov x0, x27
    mov x1, x25
    mov x2, #1
    bl c_retr
    TLDG x9, T_val_error
    cbnz x9, 90f
    sub sp, sp, #32
    stp x0, x1, [sp]
    str x2, [sp, #16]
    mov x3, x26
    mov x4, x22
    bl c_in
    cbnz x0, 22f
    mov x0, x26
    mov x1, sp
    bl c_push_slot
    mov x0, x23
    mov x1, x25
    mov x2, #1
    bl c_put_ent
22: add sp, sp, #32
    b 21b
90: RET_ARR x23

// ===========================================================================
//  Methods — grouping
// ===========================================================================

// groupBy($groupBy, $preserveKeys = false); an array of group keys nests
//   x22 preserve  x23 key slot  x24 next levels (ARR*) | 0  x25 results
//   [sp] key slot copy, [sp+32] recursion: recv slot + 2 argv slots
CM cm_groupby
    sub sp, sp, #112
    mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argtrue
    mov x22, x0
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_argp
    mov x23, x0
    mov x24, #0
    mov x0, x23
    bl c_is_cb
    cbnz x0, 2f
    ldp x9, x10, [x23]
    cmp x9, #V_ARRAY
    b.ne 2f
    ldr x11, [x10, #ARR_FLAGS]
    tst x11, #ARRF_OBJMASK
    b.ne 2f
    stp xzr, xzr, [sp]              // array_shift: the first level now
    str xzr, [sp, #16]
    ldr x11, [x10, #ARR_COUNT]
    cbz x11, 1f
    ldr x12, [x10, #ARR_ENTRIES]
    ldp x13, x14, [x12, #ENT_VAL]
    ldr x15, [x12, #ENT_VAL + 16]
    stp x13, x14, [sp]
    str x15, [sp, #16]
    mov x0, #0                      // the rest
    bl _core_arr_new
    mov x24, x0
    ldr x10, [x23, #8]
    mov x26, #1
11: ldr x9, [x10, #ARR_COUNT]
    cmp x26, x9
    b.hs 1f
    ENTP x1, x10, x26
    add x26, x26, #1
    add x1, x1, #ENT_VAL
    mov x0, x24
    bl c_push_slot
    ldr x10, [x23, #8]
    b 11b
1:  mov x23, sp
2:  mov x0, #0
    bl c_new
    mov x25, x0
    mov x26, #0
3:  ldr x9, [x19, #ARR_COUNT]
    cmp x26, x9
    b.hs 50f
    ENTP x27, x19, x26
    add x26, x26, #1
    mov x0, x23
    mov x1, x27
    mov x2, #1
    bl c_retr
    TLDG x9, T_val_error
    cbnz x9, 50f
    cmp x0, #V_ARRAY                // the group keys: an array, or one key
    b.ne 4f
    ldr x9, [x1, #ARR_FLAGS]
    tst x9, #ARRF_OBJMASK
    b.ne 4f
    mov x28, x1
    b 5f
4:  stp x0, x1, [sp, #32]
    str x2, [sp, #48]
    mov x0, #1
    bl _core_arr_new
    mov x28, x0
    add x1, sp, #32
    bl c_push_slot
5:  ldr x9, [x28, #ARR_COUNT]       // each group key
    cbz x9, 3b
    str x9, [sp, #56]
    str xzr, [sp, #64]
6:  ldp x9, x10, [sp, #56]
    cmp x10, x9
    b.hs 3b
    add x11, x10, #1
    str x11, [sp, #64]
    ENTP x12, x28, x10
    ldp x0, x1, [x12, #ENT_VAL]
    ldr x2, [x12, #ENT_VAL + 16]
    cmp x0, #V_BOOL                 // bool → int, null → ''
    b.ne 61f
    mov x0, #V_INT
61: cmp x0, #V_NULL
    b.gt 62f
    mov x0, #V_STR
    LA x1, l_c_empty
    mov x2, #0
62: stp x0, x1, [sp, #72]
    str x2, [sp, #88]
    mov x3, x2
    mov x2, x1
    mov x1, x0
    mov x0, x25
    bl _core_arr_find
    cbz x0, 63f
    ldr x0, [x0, #SLOT_A]
    b 64f
63: mov x0, #0
    bl c_new
    str x0, [sp, #96]
    mov x4, #V_ARRAY
    mov x5, x0
    mov x6, #0
    mov x0, x25
    ldp x1, x2, [sp, #72]
    ldr x3, [sp, #88]
    bl c_set
    ldr x0, [sp, #96]
64: cbz x22, 65f
    mov x1, x27                     // offsetSet($key, $value)
    mov x2, #1
    bl c_put_ent
    b 6b
65: ldp x1, x2, [x27, #ENT_VAL]     // offsetSet(null, $value)
    ldr x3, [x27, #ENT_VAL + 16]
    bl c_push
    b 6b
50: cbz x24, 59f                    // nested levels: each group grouped again
    ldr x9, [x24, #ARR_COUNT]
    cbz x9, 59f
    mov x26, #0
51: ldr x9, [x25, #ARR_COUNT]
    cmp x26, x9
    b.hs 59f
    ENTP x27, x25, x26
    add x26, x26, #1
    mov x9, #V_ARRAY                // recv
    ldr x10, [x27, #ENT_VAL + 8]
    stp x9, x10, [sp, #32]
    str xzr, [sp, #48]
    stp x9, x24, [sp, #56]          // argv[0]: the remaining levels
    str xzr, [sp, #72]
    mov x9, #V_BOOL                 // argv[1]: preserve
    stp x9, x22, [sp, #80]
    str xzr, [sp, #96]
    add x0, sp, #32
    add x1, sp, #56
    mov x2, #2
    bl cm_groupby
    str x1, [x27, #ENT_VAL + 8]
    b 51b
59: add sp, sp, #112
    RET_ARR x25

// keyBy($keyBy)
CM cm_keyby
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_argp
    mov x22, x0
    mov x0, #0
    bl c_new
    mov x23, x0
    mov x24, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 9f
    ENTP x25, x19, x24
    add x24, x24, #1
    mov x0, x22
    mov x1, x25
    mov x2, #1
    bl c_retr
    TLDG x9, T_val_error
    cbnz x9, 9f
    ldp x4, x5, [x25, #ENT_VAL]
    ldr x6, [x25, #ENT_VAL + 16]
    mov x3, x2
    mov x2, x1
    mov x1, x0
    mov x0, x23
    bl c_set
    b 1b
9:  RET_ARR x23

// countBy($countBy = null)
CM cm_countby
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_argp
    mov x22, x0
    mov x0, #0
    bl c_new
    mov x23, x0
    mov x24, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 9f
    ENTP x25, x19, x24
    add x24, x24, #1
    mov x0, x22
    mov x1, x25
    mov x2, #1
    bl c_retr                       // (a null countBy: data_get(v, null) = v)
    TLDG x9, T_val_error
    cbnz x9, 9f
    mov x3, x2
    mov x2, x1
    mov x1, x0
    mov x0, x23
    bl _core_arr_slot
    ldp x9, x10, [x0]
    cmp x9, #V_INT
    b.eq 2f
    mov x10, #0
2:  add x10, x10, #1
    mov x9, #V_INT
    stp x9, x10, [x0]
    str xzr, [x0, #16]
    b 1b
9:  RET_ARR x23

// partition($key, $operator = null, $value = null) → [passed, failed]
CM cm_partition
    sub sp, sp, #WP_SIZE
    mov x0, sp
    mov x1, x20
    mov x2, x21
    bl c_wp_init
    mov x0, #0
    bl c_new
    mov x22, x0
    mov x0, #0
    bl c_new
    mov x23, x0
    mov x24, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 8f
    ENTP x25, x19, x24
    add x24, x24, #1
    cmp x21, #1
    b.ne 2f
    mov x0, x20                     // one argument: valueRetriever($key)
    mov x1, x25
    mov x2, #1
    bl c_retr
    bl _core_val_truthy
    b 3f
2:  mov x0, sp
    mov x1, x25
    bl c_wp_test
3:  TLDG x9, T_val_error
    cbnz x9, 8f
    cmp x0, #0
    csel x0, x22, x23, ne
    mov x1, x25
    mov x2, #1
    bl c_put_ent
    b 1b
8:  mov x0, #2
    bl c_new
    mov x24, x0
    mov x1, #V_ARRAY
    mov x2, x22
    mov x3, #0
    bl c_push
    mov x0, x24
    mov x1, #V_ARRAY
    mov x2, x23
    mov x3, #0
    bl c_push
    add sp, sp, #WP_SIZE
    RET_ARR x24

// chunk($size, $preserveKeys = true)
CM cm_chunk
    mov x0, x20
    mov x1, x21
    mov x2, #0
    mov x3, #0
    bl c_argint
    mov x22, x0
    mov x23, #1
    cmp x21, #2
    b.lo 1f
    mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argtrue
    mov x23, x0
1:  mov x0, #0
    bl c_new
    mov x24, x0
    cmp x22, #0
    b.le 9f
    mov x25, #0
2:  ldr x9, [x19, #ARR_COUNT]
    cmp x25, x9
    b.hs 9f
    udiv x10, x25, x22
    msub x10, x10, x22, x25
    cbnz x10, 3f
    mov x0, x22                     // a new chunk
    bl c_new
    mov x26, x0
    mov x0, x24
    mov x1, #V_ARRAY
    mov x2, x26
    mov x3, #0
    bl c_push
3:  ENTP x1, x19, x25
    add x25, x25, #1
    mov x0, x26
    mov x2, x23
    bl c_put_ent
    b 2b
9:  RET_ARR x24

// ===========================================================================
//  Methods — strings, aggregates
// ===========================================================================

// implode($value, $glue = null)
CM cm_implode
    mov x0, x20
    bl c_is_cb
    cbz x0, 2f
    mov x0, x19                     // a callable: implode($glue ?? '', map)
    mov x1, x20
    bl c_map
    mov x22, x0
    mov x0, x20
    mov x1, x21
    mov x2, #1
    b 5f
2:  ldr x9, [x19, #ARR_COUNT]       // rows / objects: pluck($value)
    cbz x9, 4f
    ldr x10, [x19, #ARR_ENTRIES]
    ldp x0, x1, [x10, #ENT_VAL]
    cmp x0, #V_ARRAY
    b.eq 3f
    cmp x0, #V_OBJECT
    b.ne 4f
3:  sub sp, sp, #32                 // a receiver slot for pluck
    mov x9, #V_ARRAY
    stp x9, x19, [sp]
    str xzr, [sp, #16]
    mov x0, sp
    mov x1, x20
    mov x2, #1
    bl cm_pluck
    add sp, sp, #32
    mov x22, x1
    mov x0, x20
    mov x1, x21
    mov x2, #1
    b 5f
4:  mov x22, x19                    // implode($value ?? '', $items)
    mov x0, x20
    mov x1, x21
    mov x2, #0
5:  bl c_argp
    ldp x9, x1, [x0]
    ldr x2, [x0, #16]
    mov x0, x9
    cmp x0, #V_NULL
    b.gt 6f
    LA x0, l_c_empty
    mov x1, #0
    b 7f
6:  bl _core_val_to_str
7:  mov x2, x1
    mov x1, x0
    mov x0, x22
    bl c_join
    mov x2, x1
    mov x1, x0
    mov x0, #V_STR
    LEAVE

// join($glue, $finalGlue = '')
CM cm_join
    cmp x21, #2
    b.lo 1f
    ldp x0, x1, [x20, #SLOT_SIZE]
    ldr x2, [x20, #SLOT_SIZE + 16]
    bl _core_val_to_str
    mov x23, x0
    mov x24, x1
    cbnz x24, 2f
1:  ARGV 0
    bl _core_val_to_str
    mov x2, x1
    mov x1, x0
    mov x0, x19
    bl c_join
    mov x2, x1
    mov x1, x0
    mov x0, #V_STR
    LEAVE
2:  ldr x22, [x19, #ARR_COUNT]
    cbnz x22, 3f
    mov x0, #V_STR
    LA x1, l_c_empty
    mov x2, #0
    LEAVE
3:  sub x22, x22, #1
    ENTP x25, x19, x22
    cbnz x22, 4f
    ldp x0, x1, [x25, #ENT_VAL]     // one item: the item itself
    ldr x2, [x25, #ENT_VAL + 16]
    LEAVE
4:  mov x0, x19                     // implode($glue) of all but the last
    mov x1, #0
    mov x2, x22
    mov x3, #1
    bl c_slice
    mov x26, x0
    ARGV 0
    bl _core_val_to_str
    mov x2, x1
    mov x1, x0
    mov x0, x26
    bl c_join
    mov x26, x0
    mov x27, x1
    ldp x0, x1, [x25, #ENT_VAL]
    ldr x2, [x25, #ENT_VAL + 16]
    bl _core_val_to_str
    mov x28, x0
    mov x22, x1
    add x0, x27, x24
    add x0, x0, x22
    add x0, x0, #1
    bl c_alloc
    str x0, [sp, #-16]!
    mov x1, x26
    mov x2, x27
    bl _core_mem_copy
    mov x1, x23
    mov x2, x24
    bl _core_mem_copy
    mov x1, x28
    mov x2, x22
    bl _core_mem_copy
    ldr x1, [sp], #16
    add x2, x27, x24
    add x2, x2, x22
    mov x0, #V_STR
    LEAVE

// sum($callback = null): reduce(fn ($r, $item) => $r + $callback($item), 0)
CM cm_sum
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_argp
    mov x22, x0
    mov x25, #V_INT
    mov x26, #0
    mov x27, #0
    mov x23, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x23, x9
    b.hs 9f
    ENTP x24, x19, x23
    add x23, x23, #1
    mov x0, x22
    mov x1, x24
    mov x2, #0
    bl c_retr
    mov x3, x0
    mov x4, x1
    mov x5, x2
    mov x0, x25
    mov x1, x26
    mov x2, x27
    bl _core_val_add
    mov x25, x0
    mov x26, x1
    mov x27, x2
    TLDG x9, T_val_error
    cbz x9, 1b
9:  mov x0, x25
    mov x1, x26
    mov x2, x27
    LEAVE

// avg($callback = null) / average(): the non-null values' mean, or null
CM cm_avg
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_argp
    mov x22, x0
    mov x25, #V_INT
    mov x26, #0
    mov x27, #0
    mov x28, #0                     // how many
    mov x23, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x23, x9
    b.hs 8f
    ENTP x24, x19, x23
    add x23, x23, #1
    mov x0, x22
    mov x1, x24
    mov x2, #0
    bl c_retr
    cmp x0, #V_NULL
    b.le 1b
    add x28, x28, #1
    mov x3, x0
    mov x4, x1
    mov x5, x2
    mov x0, x25
    mov x1, x26
    mov x2, x27
    bl _core_val_add
    mov x25, x0
    mov x26, x1
    mov x27, x2
    TLDG x9, T_val_error
    cbz x9, 1b
8:  cbz x28, 9f
    mov x0, x25
    mov x1, x26
    mov x2, x27
    mov x3, #V_INT
    mov x4, x28
    mov x5, #0
    bl _core_val_div
    LEAVE
9:  RET_NULL

// min($callback = null) / max(): the smallest / largest non-null retrieved
// value ($value < $result; max: $result < $value), null when none
CM cm_min
    mov x28, #0
    b 1f
CM cm_max
    mov x28, #1
1:  mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_argp
    mov x22, x0
    mov x25, #V_NULL
    mov x26, #0
    mov x27, #0
    mov x23, #0
2:  ldr x9, [x19, #ARR_COUNT]
    cmp x23, x9
    b.hs 9f
    ENTP x24, x19, x23
    add x23, x23, #1
    mov x0, x22
    mov x1, x24
    mov x2, #0
    bl c_retr
    TLDG x9, T_val_error
    cbnz x9, 9f
    cmp x0, #V_NULL
    b.le 2b
    cmp x25, #V_NULL
    b.le 5f
    sub sp, sp, #32
    stp x0, x1, [sp]
    str x2, [sp, #16]
    cbnz x28, 3f
    mov x3, x25                     // min: $value < $result
    mov x4, x26
    mov x5, x27
    b 4f
3:  mov x3, x0                      // max: $result < $value
    mov x4, x1
    mov x5, x2
    mov x0, x25
    mov x1, x26
    mov x2, x27
4:  bl _core_val_compare
    sxtw x9, w0
    ldp x0, x1, [sp]
    ldr x2, [sp, #16]
    add sp, sp, #32
    tbz x9, #63, 2b
5:  mov x25, x0
    mov x26, x1
    mov x27, x2
    b 2b
9:  mov x0, x25
    mov x1, x26
    mov x2, x27
    LEAVE

// median($key = null)
CM cm_median
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_argp
    mov x22, x0
    mov x0, #0                      // the non-null values (pluck)
    bl c_new
    mov x23, x0
    mov x24, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 2f
    ENTP x1, x19, x24
    add x24, x24, #1
    mov x0, x22
    mov x2, #0
    bl c_retr
    cmp x0, #V_NULL
    b.le 1b
    mov x3, x2
    mov x2, x1
    mov x1, x0
    mov x0, x23
    bl c_push
    b 1b
2:  TLDG x9, T_val_error
    cbnz x9, 9f
    ldr x24, [x23, #ARR_COUNT]
    cbz x24, 9f
    mov x0, x23                     // sort()->values()
    adr x1, c_cmp_val
    mov x2, #0
    bl c_sort
    mov x25, x0
    lsr x26, x24, #1
    tbz x24, #0, 3f
    ldr x9, [x25, x26, lsl #3]      // odd: the middle one
    ldp x0, x1, [x9, #ENT_VAL]
    ldr x2, [x9, #ENT_VAL + 16]
    LEAVE
3:  sub x9, x26, #1                 // even: the two middle ones' average
    ldr x9, [x25, x9, lsl #3]       //   (0 + $a + $b) / 2
    ldp x3, x4, [x9, #ENT_VAL]
    ldr x5, [x9, #ENT_VAL + 16]
    mov x0, #V_INT
    mov x1, #0
    mov x2, #0
    bl _core_val_add
    ldr x9, [x25, x26, lsl #3]
    ldp x3, x4, [x9, #ENT_VAL]
    ldr x5, [x9, #ENT_VAL + 16]
    bl _core_val_add
    mov x3, #V_INT
    mov x4, #2
    mov x5, #0
    bl _core_val_div
    LEAVE
9:  RET_NULL

// ===========================================================================
//  Methods — tests
// ===========================================================================

// contains($key, $operator = null, $value = null) / some() /
// doesntContain(): one argument: a callable is tried on ($value, $key),
// anything else is in_array(); more: operatorForWhere
CM cm_doesntcontain
    mov x28, #1
    b 1f
CM cm_contains
    mov x28, #0
1:  cmp x21, #1
    b.ne 5f
    mov x0, x20
    bl c_is_cb
    cbz x0, 3f
    mov x0, x19
    adr x1, p_cb
    mov x2, x20
    bl c_any
    b 8f
3:  ARGV 0
    mov x3, x19
    mov x4, #0
    bl c_in
    b 8f
5:  sub sp, sp, #WP_SIZE
    mov x0, sp
    mov x1, x20
    mov x2, x21
    bl c_wp_init
    mov x0, x19
    adr x1, p_wp
    mov x2, sp
    bl c_any
    add sp, sp, #WP_SIZE
8:  eor x0, x0, x28
    RET_BOOL x0

// containsStrict($key, $value = null): two arguments: data_get($item,
// $key) === $value; a callable: array_any($items, $key); else in_array
// strictly
CM cm_containsstrict
    cmp x21, #2
    b.ne 3f
    mov x0, x19
    mov x1, x20
    mov x2, #OP_ID
    add x3, x20, #SLOT_SIZE
    bl c_where_kov
    ldr x0, [x0, #ARR_COUNT]
    RET_BOOL x0
3:  mov x0, x20                     // a callable: array_any($items, $key)
    bl c_is_cb
    cbz x0, 5f
    mov x0, x19
    adr x1, p_cb
    mov x2, x20
    bl c_any
    RET_BOOL x0
5:  ARGV 0
    mov x3, x19
    mov x4, #1
    bl c_in
    RET_BOOL x0
7:  mov x0, #0
    RET_BOOL x0

// every($key, $operator = null, $value = null)
CM cm_every
    cmp x21, #1
    b.ne 5f
    mov x22, #0                     // valueRetriever($key)($value, $key)
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x22, x9
    b.hs 8f
    ENTP x1, x19, x22
    add x22, x22, #1
    mov x0, x20
    mov x2, #1
    bl c_retr
    bl _core_val_truthy
    TLDG x9, T_val_error
    cbnz x9, 7f
    cbnz x0, 1b
7:  mov x0, #0
    RET_BOOL x0
5:  sub sp, sp, #WP_SIZE
    mov x0, sp
    mov x1, x20
    mov x2, x21
    bl c_wp_init
    mov x0, x19
    adr x1, p_wp
    mov x2, sp
    mov x3, #1
    bl c_filter                     // the failures
    add sp, sp, #WP_SIZE
    ldr x0, [x0, #ARR_COUNT]
    cbnz x0, 7b
8:  mov x0, #1
    RET_BOOL x0

// search($value, $strict = false): the first key, or false
CM cm_search
    mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argtrue
    mov x23, x0
    mov x0, x20
    bl c_is_cb
    mov x24, x0
    mov x22, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x22, x9
    b.hs 8f
    ENTP x25, x19, x22
    add x22, x22, #1
    cbz x24, 2f
    mov x0, x20
    mov x1, x25
    bl c_truthy_call
    TLDG x9, T_val_error
    cbnz x9, 8f
    cbz x0, 1b
    b 5f
2:  ldp x0, x1, [x25, #ENT_VAL]
    ldr x2, [x25, #ENT_VAL + 16]
    ldp x3, x4, [x20]
    ldr x5, [x20, #16]
    cbz x23, 3f
    bl _core_val_strict_eq
    b 4f
3:  bl _core_val_loose_eq
4:  cbz x0, 1b
5:  ldp x0, x1, [x25, #ENT_KEY]
    ldr x2, [x25, #ENT_KEY + 16]
    LEAVE
8:  mov x0, #0
    RET_BOOL x0

// firstOrFail($key = null, $operator = null, $value = null)
CM cm_firstorfail
    sub sp, sp, #WP_SIZE
    cbz x21, 1f
    mov x0, sp
    mov x1, x20
    mov x2, x21
    bl c_wp_init
1:  mov x22, #0
2:  ldr x9, [x19, #ARR_COUNT]
    cmp x22, x9
    b.hs 8f
    ENTP x23, x19, x22
    add x22, x22, #1
    cbz x21, 5f
    mov x0, sp
    mov x1, x23
    bl c_wp_test
    TLDG x9, T_val_error
    cbnz x9, 9f
    cbz x0, 2b
5:  add sp, sp, #WP_SIZE
    ldp x0, x1, [x23, #ENT_VAL]
    ldr x2, [x23, #ENT_VAL + 16]
    LEAVE
8:  LA x0, l_c_inf
    LA x1, l_c_empty
    bl _core_val_throw
9:  add sp, sp, #WP_SIZE
    RET_NULL

// whereBetween($key, $values): >= the first and <= the last
CM cm_wherebetween
    sub sp, sp, #32
    ldp x0, x1, [x20, #SLOT_SIZE]
    ldr x2, [x20, #SLOT_SIZE + 16]
    bl c_arrayable
    mov x22, x0
    stp xzr, xzr, [sp]
    str xzr, [sp, #16]
    ldr x9, [x22, #ARR_COUNT]
    cbz x9, 1f
    ldr x10, [x22, #ARR_ENTRIES]
    ldp x11, x12, [x10, #ENT_VAL]
    ldr x13, [x10, #ENT_VAL + 16]
    stp x11, x12, [sp]
    str x13, [sp, #16]
1:  mov x0, x19
    mov x1, x20
    mov x2, #OP_GE
    mov x3, sp
    bl c_where_kov
    mov x23, x0
    stp xzr, xzr, [sp]
    str xzr, [sp, #16]
    ldr x9, [x22, #ARR_COUNT]
    cbz x9, 2f
    sub x11, x9, #1
    ENTP x10, x22, x11
    ldp x11, x12, [x10, #ENT_VAL]
    ldr x13, [x10, #ENT_VAL + 16]
    stp x11, x12, [sp]
    str x13, [sp, #16]
2:  mov x0, x23
    mov x1, x20
    mov x2, #OP_LE
    mov x3, sp
    bl c_where_kov
    add sp, sp, #32
    RET_ARR x0

// ===========================================================================
//  Methods — changing the collection (return $this)
// ===========================================================================

// push(...$values)
CM cm_push
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    mov x9, #SLOT_SIZE
    madd x1, x22, x9, x20
    add x22, x22, #1
    mov x0, x19
    bl c_push_slot
    b 1b
9:  RET_ARR x19

// add($item)
CM cm_add
    cbz x21, 9f
    mov x0, x19
    mov x1, x20
    bl c_push_slot
9:  RET_ARR x19

// put($key, $value): a null key appends
CM cm_put
    mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argp
    mov x22, x0
    ldr x9, [x20]
    cmp x9, #V_NULL
    b.gt 1f
    mov x0, x19
    mov x1, x22
    bl c_push_slot
    RET_ARR x19
1:  mov x0, x19
    mov x1, x20
    mov x2, x22
    bl c_set_slot
    RET_ARR x19

// prepend($value, $key = null): no key: array_unshift (integer keys
// renumbered); a key: [$key => $value] + $items
CM cm_prepend
    mov x0, #0
    bl c_new
    mov x22, x0
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_argp
    mov x23, x0
    cmp x21, #2
    b.hs 5f
    mov x0, x22
    mov x1, x23
    bl c_push_slot
    mov x24, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 8f
    ENTP x1, x19, x24
    add x24, x24, #1
    mov x0, x22
    mov x2, #0
    bl c_put_ent
    b 1b
5:  mov x0, x22
    add x1, x20, #SLOT_SIZE
    mov x2, x23
    bl c_set_slot
    mov x24, #0
6:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 8f
    ENTP x25, x19, x24
    add x24, x24, #1
    mov x0, x22
    ldp x1, x2, [x25, #ENT_KEY]
    ldr x3, [x25, #ENT_KEY + 16]
    bl _core_arr_find
    cbnz x0, 6b
    mov x0, x22
    mov x1, x25
    mov x2, #1
    bl c_put_ent
    b 6b
8:  mov x0, x19
    mov x1, x22
    bl c_assign
    RET_ARR x19

// pull($key, $default = null): the value (or the default), removed
CM cm_pull
    ldp x1, x2, [x20]
    ldr x3, [x20, #16]
    mov x0, x19
    bl c_index
    tbnz x0, #63, 8f
    mov x22, x0
    ENTP x23, x19, x22
    ldp x24, x25, [x23, #ENT_VAL]
    ldr x26, [x23, #ENT_VAL + 16]
    mov x0, x19
    mov x1, x22
    bl c_remove
    mov x0, x24
    mov x1, x25
    mov x2, x26
    LEAVE
8:  mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argdef
    LEAVE

// forget($keys)
CM cm_forget
    NOARG 0, 9f
    ARGV 0
    bl c_arrayable
    mov x22, x0
    mov x23, #0
1:  ldr x9, [x22, #ARR_COUNT]
    cmp x23, x9
    b.hs 9f
    ENTP x10, x22, x23
    add x23, x23, #1
    mov x0, x19
    ldp x1, x2, [x10, #ENT_VAL]
    ldr x3, [x10, #ENT_VAL + 16]
    bl c_index
    tbnz x0, #63, 1b
    mov x1, x0
    mov x0, x19
    bl c_remove
    b 1b
9:  RET_ARR x19

// transform($callback): the items replaced by map($callback)
CM cm_transform
    NOARG 0, 9f
    mov x0, x19
    mov x1, x20
    bl c_map
    mov x1, x0
    mov x0, x19
    bl c_assign
9:  RET_ARR x19

// pop($count = 1) / shift($count = 1)
CM cm_pop
    mov x28, #0
    b 1f
CM cm_shift
    mov x28, #1
1:  mov x0, x20
    mov x1, x21
    mov x2, #0
    mov x3, #1
    bl c_argint
    mov x22, x0
    cmp x22, #1
    b.lt 7f
    b.gt 5f
    bl c_take1                      // one: the item (null when empty)
    LEAVE
5:  mov x0, #0                      // more: a collection of them
    bl c_new
    mov x23, x0
6:  cbz x22, 8f
    ldr x9, [x19, #ARR_COUNT]
    cbz x9, 8f
    sub x22, x22, #1
    bl c_take1
    mov x3, x2
    mov x2, x1
    mov x1, x0
    mov x0, x23
    bl c_push
    b 6b
7:  mov x0, #0
    bl c_new
    mov x23, x0
8:  RET_ARR x23

// (t,a,b) c_take1 — inside cm_pop/cm_shift (x19 items, x28 1: shift):
// array_pop / array_shift
c_take1:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    ldr x9, [x19, #ARR_COUNT]
    cbz x9, 8f
    cbnz x28, 5f
    sub x10, x9, #1                 // pop
    ENTP x11, x19, x10
    ldp x12, x13, [x11, #ENT_VAL]
    ldr x14, [x11, #ENT_VAL + 16]
    stp x12, x13, [sp, #16]
    str x14, [sp, #32]
    str x10, [x19, #ARR_COUNT]
    ldp x12, x13, [x11, #ENT_KEY]   // the next key goes back down
    cmp x12, #V_INT
    b.ne 9f
    ldr x14, [x19, #ARR_NEXT]
    sub x14, x14, #1
    cmp x13, x14
    b.ne 9f
    str x14, [x19, #ARR_NEXT]
    b 9f
5:  ldr x11, [x19, #ARR_ENTRIES]    // shift: the rest, integer keys renumbered
    ldp x12, x13, [x11, #ENT_VAL]
    ldr x14, [x11, #ENT_VAL + 16]
    stp x12, x13, [sp, #16]
    str x14, [sp, #32]
    stp x22, x23, [sp, #-32]!
    str x24, [sp, #16]
    mov x0, #0
    bl c_new
    mov x22, x0
    mov x23, #1
6:  ldr x9, [x19, #ARR_COUNT]
    cmp x23, x9
    b.hs 7f
    ENTP x1, x19, x23
    add x23, x23, #1
    mov x0, x22
    mov x2, #0
    bl c_put_ent
    b 6b
7:  mov x0, x19
    mov x1, x22
    bl c_assign
    ldr x24, [sp, #16]
    ldp x22, x23, [sp], #32
    b 9f
8:  stp xzr, xzr, [sp, #16]
    str xzr, [sp, #32]
9:  ldp x0, x1, [sp, #16]
    ldr x2, [sp, #32]
    ldp x29, x30, [sp], #48
    ret

// ===========================================================================
//  Methods — new collections
// ===========================================================================

// merge($items): array_merge
CM cm_merge
    mov x0, #0
    bl c_new
    mov x22, x0
    mov x1, x19
    bl c_merge_into
    cbz x21, 9f
    ARGV 0
    bl c_arrayable
    mov x1, x0
    mov x0, x22
    bl c_merge_into
9:  RET_ARR x22

// union($items): $items + …
CM cm_union
    mov x0, x19
    bl c_copy
    mov x22, x0
    cbz x21, 9f
    ARGV 0
    bl c_arrayable
    mov x23, x0
    mov x24, #0
1:  ldr x9, [x23, #ARR_COUNT]
    cmp x24, x9
    b.hs 9f
    ENTP x25, x23, x24
    add x24, x24, #1
    mov x0, x22
    ldp x1, x2, [x25, #ENT_KEY]
    ldr x3, [x25, #ENT_KEY + 16]
    bl _core_arr_find
    cbnz x0, 1b
    mov x0, x22
    mov x1, x25
    mov x2, #1
    bl c_put_ent
    b 1b
9:  RET_ARR x22

// concat($source): each value pushed
CM cm_concat
    mov x0, x19
    bl c_copy
    mov x22, x0
    cbz x21, 9f
    ARGV 0
    bl c_arrayable
    mov x23, x0
    mov x24, #0
1:  ldr x9, [x23, #ARR_COUNT]
    cmp x24, x9
    b.hs 9f
    ENTP x1, x23, x24
    add x24, x24, #1
    add x1, x1, #ENT_VAL
    mov x0, x22
    bl c_push_slot
    b 1b
9:  RET_ARR x22

// flatten($depth = INF)
CM cm_flatten
    mov x2, #0
    cbz x21, 1f
    ldr x9, [x20]
    cmp x9, #V_FLOAT                // INF (any float: all the way)
    b.eq 1f
    ARGV 0
    bl _core_val_to_int
    mov x2, x0
1:  mov x22, x2
    mov x0, #0
    bl c_new
    mov x23, x0
    mov x1, x19
    mov x2, x22
    bl c_flatten
    RET_ARR x23

CM cm_collapse
    mov x0, x19
    bl c_collapse
    RET_ARR x0

// flatMap($callback): map()->collapse()
CM cm_flatmap
    NOARG 0, 9f
    mov x0, x19
    mov x1, x20
    bl c_map
    bl c_collapse
    RET_ARR x0
9:  RET_NULL

// flip(): array_flip (only int and string values can be keys)
CM cm_flip
    mov x0, #0
    bl c_new
    mov x22, x0
    mov x23, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x23, x9
    b.hs 9f
    ENTP x24, x19, x23
    add x23, x23, #1
    ldr x9, [x24, #ENT_VAL]
    cmp x9, #V_INT
    b.eq 2f
    cmp x9, #V_STR
    b.ne 1b
2:  mov x0, x22
    add x1, x24, #ENT_VAL
    add x2, x24, #ENT_KEY
    bl c_set_slot
    b 1b
9:  RET_ARR x22

// slice($offset, $length = null)
CM cm_slice
    mov x0, x20
    mov x1, x21
    mov x2, #0
    mov x3, #0
    bl c_argint
    mov x22, x0
    mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_arg_null
    eor x23, x0, #1
    mov x0, x20
    mov x1, x21
    mov x2, #1
    mov x3, #0
    bl c_argint
    mov x2, x0
    mov x0, x19
    mov x1, x22
    mov x3, x23
    bl c_slice
    RET_ARR x0

// take($limit): a negative limit takes from the end
CM cm_take
    mov x0, x20
    mov x1, x21
    mov x2, #0
    mov x3, #0
    bl c_argint
    mov x1, #0
    mov x2, x0
    cmp x0, #0
    b.ge 1f
    mov x1, x0
    neg x2, x0
1:  mov x0, x19
    mov x3, #1
    bl c_slice
    RET_ARR x0

// skip($count)
CM cm_skip
    mov x0, x20
    mov x1, x21
    mov x2, #0
    mov x3, #0
    bl c_argint
    mov x1, x0
    mov x0, x19
    mov x2, #0
    mov x3, #0
    bl c_slice
    RET_ARR x0

// forPage($page, $perPage): slice(max(0, ($page - 1) * $perPage), $perPage)
CM cm_forpage
    mov x0, x20
    mov x1, x21
    mov x2, #0
    mov x3, #1
    bl c_argint
    mov x22, x0
    mov x0, x20
    mov x1, x21
    mov x2, #1
    mov x3, #0
    bl c_argint
    mov x2, x0
    sub x1, x22, #1
    mul x1, x1, x2
    cmp x1, #0
    csel x1, xzr, x1, lt
    mov x0, x19
    mov x3, #1
    bl c_slice
    RET_ARR x0

// only($keys) / except($keys): the items with / without those keys (a
// null argument: all of them)
CM cm_only
    mov x28, #0
    b 1f
CM cm_except
    mov x28, #1
1:  mov x0, x20
    mov x1, x21
    mov x2, #0
    bl c_arg_null
    cbz x0, 2f
    mov x0, x19
    bl c_copy
    RET_ARR x0
2:  mov x0, x20
    mov x1, x21
    bl c_keys_arg
    mov x22, x0
    mov x0, #0
    bl c_new
    mov x23, x0
    cbnz x28, 5f
    mov x24, #0                     // only: in the order of the items
3:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 9f
    ENTP x25, x19, x24
    add x24, x24, #1
    ldp x0, x1, [x25, #ENT_KEY]
    ldr x2, [x25, #ENT_KEY + 16]
    mov x3, x22
    bl c_key_in
    cbz x0, 3b
    mov x0, x23
    mov x1, x25
    mov x2, #1
    bl c_put_ent
    b 3b
5:  mov x24, #0                     // except
6:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 9f
    ENTP x25, x19, x24
    add x24, x24, #1
    ldp x0, x1, [x25, #ENT_KEY]
    ldr x2, [x25, #ENT_KEY + 16]
    mov x3, x22
    bl c_key_in
    cbnz x0, 6b
    mov x0, x23
    mov x1, x25
    mov x2, #1
    bl c_put_ent
    b 6b
9:  RET_ARR x23

// bool c_key_in(kt, ka, kb, ARR* keys) — a key equals some value of keys
// once both are array keys
c_key_in:
    ENTER
    mov x19, x3
    bl _core_arr_norm_key
    mov x20, x0
    mov x21, x1
    mov x22, x2
    mov x23, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x23, x9
    b.hs 8f
    ENTP x10, x19, x23
    add x23, x23, #1
    ldp x0, x1, [x10, #ENT_VAL]
    ldr x2, [x10, #ENT_VAL + 16]
    bl _core_arr_norm_key
    cmp x0, x20
    b.ne 1b
    cmp x0, #V_INT
    b.ne 2f
    cmp x1, x21
    b.ne 1b
    b 7f
2:  cmp x2, x22
    b.ne 1b
    mov x2, x22
    mov x0, x1
    mov x1, x21
    bl _core_mem_eq
    cbz x0, 1b
7:  mov x0, #1
    LEAVE
8:  mov x0, #0
    LEAVE

// diff($items) / intersect($items): (string) comparisons, keys kept
CM cm_diff
    mov x28, #1
    b 1f
CM cm_intersect
    mov x28, #0
1:  mov x0, #0
    bl c_new
    mov x22, x0
    cbz x21, 9f
    ARGV 0
    bl c_arrayable
    mov x23, x0
    mov x24, #0
2:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 9f
    ENTP x25, x19, x24
    add x24, x24, #1
    ldp x0, x1, [x25, #ENT_VAL]
    ldr x2, [x25, #ENT_VAL + 16]
    bl _core_val_to_str
    mov x26, x0
    mov x27, x1
    mov x0, #0                      // found among the others?
    str x24, [sp, #-16]!
    mov x24, #0
3:  ldr x9, [x23, #ARR_COUNT]
    cmp x24, x9
    b.hs 5f
    ENTP x10, x23, x24
    add x24, x24, #1
    ldp x0, x1, [x10, #ENT_VAL]
    ldr x2, [x10, #ENT_VAL + 16]
    bl _core_val_to_str
    cmp x1, x27
    b.ne 31f
    mov x2, x27
    mov x1, x26
    bl _core_mem_eq
    cbnz x0, 5f
31: mov x0, #0
    b 3b
5:  ldr x24, [sp], #16
    cmp x0, #0
    cset x0, ne
    cmp x0, x28
    b.eq 2b                         // diff: found / intersect: not found
    mov x0, x22
    mov x1, x25
    mov x2, #1
    bl c_put_ent
    b 2b
9:  RET_ARR x22

// diffKeys($items) / intersectByKeys($items)
CM cm_diffkeys
    mov x28, #1
    b 1f
CM cm_intersectbykeys
    mov x28, #0
1:  mov x0, #0
    bl c_new
    mov x22, x0
    cbz x21, 9f
    ARGV 0
    bl c_arrayable
    mov x23, x0
    mov x24, #0
2:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 9f
    ENTP x25, x19, x24
    add x24, x24, #1
    mov x0, x23
    ldp x1, x2, [x25, #ENT_KEY]
    ldr x3, [x25, #ENT_KEY + 16]
    bl _core_arr_find
    cmp x0, #0
    cset x0, ne
    cmp x0, x28
    b.eq 2b
    mov x0, x22
    mov x1, x25
    mov x2, #1
    bl c_put_ent
    b 2b
9:  RET_ARR x22

// combine($values): array_combine
CM cm_combine
    ARGV 0
    bl c_arrayable
    mov x22, x0
    ldr x9, [x22, #ARR_COUNT]
    ldr x10, [x19, #ARR_COUNT]
    cmp x9, x10
    b.ne 8f
    mov x0, x10
    bl c_new
    mov x23, x0
    mov x24, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x24, x9
    b.hs 9f
    ENTP x1, x19, x24
    ENTP x2, x22, x24
    add x24, x24, #1
    add x1, x1, #ENT_VAL
    add x2, x2, #ENT_VAL
    mov x0, x23
    bl c_set_slot
    b 1b
8:  LA x0, l_c_valerr
    LA x1, l_c_combine
    bl _core_val_throw
    RET_NULL
9:  RET_ARR x23

// zip(...$items): array_map(fn (...$v) => new Collection($v), $this, ...)
CM cm_zip
    sub sp, sp, #64                 // the arrays (≤ 8)
    cmp x21, #7
    b.hi 80f
    str x19, [sp]
    ldr x23, [x19, #ARR_COUNT]      // the longest
    mov x22, #0
1:  cmp x22, x21
    b.hs 2f
    mov x9, #SLOT_SIZE
    madd x9, x22, x9, x20
    ldp x0, x1, [x9]
    ldr x2, [x9, #16]
    bl c_arrayable
    add x22, x22, #1
    str x0, [sp, x22, lsl #3]
    ldr x9, [x0, #ARR_COUNT]
    cmp x9, x23
    csel x23, x9, x23, hi
    b 1b
2:  mov x0, x23
    bl c_new
    mov x24, x0
    mov x25, #0                     // the row
3:  cmp x25, x23
    b.hs 9f
    add x0, x21, #1
    bl c_new
    mov x26, x0
    mov x27, #0                     // the array
4:  cmp x27, x21
    b.hi 6f
    ldr x10, [sp, x27, lsl #3]
    add x27, x27, #1
    ldr x9, [x10, #ARR_COUNT]
    cmp x25, x9
    b.hs 5f
    ENTP x1, x10, x25
    add x1, x1, #ENT_VAL
    mov x0, x26
    bl c_push_slot
    b 4b
5:  mov x0, x26
    mov x1, #V_NULL
    mov x2, #0
    mov x3, #0
    bl c_push
    b 4b
6:  mov x0, x24
    mov x1, #V_ARRAY
    mov x2, x26
    mov x3, #0
    bl c_push
    add x25, x25, #1
    b 3b
80: LSTR x0, "zip() takes at most 7 arguments here"
    bl _core_val_set_error
    add sp, sp, #64
    RET_NULL
9:  add sp, sp, #64
    RET_ARR x24

// reduce($callback, $initial = null): $carry = $callback($carry, $value, $key)
CM cm_reduce
    sub sp, sp, #32
    mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_argp
    ldp x9, x10, [x0]
    ldr x11, [x0, #16]
    stp x9, x10, [sp]
    str x11, [sp, #16]
    cbz x21, 9f
    mov x22, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x22, x9
    b.hs 9f
    ENTP x23, x19, x22
    add x22, x22, #1
    mov x0, x20
    mov x1, #3
    mov x2, sp
    add x3, x23, #ENT_VAL
    add x4, x23, #ENT_KEY
    bl c_calls
    mov x9, x0
    mov x3, x2
    mov x2, x1
    mov x1, x9
    mov x0, sp
    bl c_store
    TLDG x9, T_val_error
    cbz x9, 1b
9:  ldp x0, x1, [sp]
    ldr x2, [sp, #16]
    add sp, sp, #32
    LEAVE

// pipe($callback): $callback($this)
CM cm_pipe
    NOARG 0, 9f
    mov x0, x20
    mov x1, x19
    mov x2, #0
    bl c_callself
    LEAVE
9:  RET_NULL

// tap($callback): $callback($this); $this
CM cm_tap
    NOARG 0, 9f
    mov x0, x20
    mov x1, x19
    mov x2, #0
    bl c_callself
9:  RET_ARR x19

// when($value, $callback, $default = null) / unless(…): the callback (or the
// default) with ($this, $value); its result, or $this when null. With no
// callback Laravel returns a higher-order proxy: not provided.
CM cm_unless
    mov x28, #1
    b 1f
CM cm_when
    mov x28, #0
1:  cmp x21, #2
    b.lo 80f
    sub sp, sp, #32
    mov x0, x20                     // $value: a closure is called with $this
    bl c_is_cb
    cbz x0, 2f
    mov x0, x20
    mov x1, x19
    mov x2, #0
    bl c_callself
    b 3f
2:  ldp x0, x1, [x20]
    ldr x2, [x20, #16]
3:  mov x9, x0
    mov x3, x2
    mov x2, x1
    mov x1, x9
    mov x0, sp
    bl c_store
    ldp x0, x1, [sp]
    ldr x2, [sp, #16]
    bl _core_val_truthy
    eor x0, x0, x28
    add x22, x20, #SLOT_SIZE        // the callback
    cbnz x0, 4f
    mov x0, x20                     // the default, when given
    mov x1, x21
    mov x2, #2
    bl c_arg_null
    cbnz x0, 8f
    add x22, x20, #(2 * SLOT_SIZE)
4:  mov x0, x22
    mov x1, x19
    mov x2, sp
    bl c_callself
    cmp x0, #V_NULL
    b.le 8f
    add sp, sp, #32
    LEAVE
8:  add sp, sp, #32
    RET_ARR x19
80: LSTR x0, "Higher-order collection proxies are not supported"
    bl _core_val_set_error
    RET_NULL

// whenEmpty($callback, $default = null) / whenNotEmpty(…):
// when($this->isEmpty(), …)
CM cm_whennotempty
    mov x28, #1
    b 1f
CM cm_whenempty
    mov x28, #0
1:  ldr x9, [x19, #ARR_COUNT]
    cmp x9, #0
    cset x9, eq
    eor x9, x9, x28
    mov x22, x20
    cbnz x9, 4f
    mov x0, x20
    mov x1, x21
    mov x2, #1
    bl c_arg_null
    cbnz x0, 8f
    add x22, x20, #SLOT_SIZE
4:  cbz x21, 8f
    sub sp, sp, #32
    mov x9, #V_BOOL
    eor x10, x28, #1                // the condition's value
    ldr x11, [x19, #ARR_COUNT]
    cmp x11, #0
    cset x10, eq
    eor x10, x10, x28
    stp x9, x10, [sp]
    str xzr, [sp, #16]
    mov x0, x22
    mov x1, x19
    mov x2, sp
    bl c_callself
    add sp, sp, #32
    cmp x0, #V_NULL
    b.le 8f
    LEAVE
8:  RET_ARR x19

CM cm_jsonserialize
    mov x0, x19
    bl c_toarray
    RET_ARR x0

SECTION_CSTRING
l_c_combine: .asciz "array_combine(): Argument #1 ($keys) and argument #2 ($values) must have the same number of elements"
SECTION_TEXT
.p2align 2

// method name (lower case) → handler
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
