// ============================================================================
//  Collections' registrations (include/registry.inc): Illuminate\Support\
//  Collection is a flagged array (ARRF_COLL, core/value.inc), registered as
//  an array class — the core hands it __toString, __get, its methods and
//  `new` — plus collect() and the Collection:: helpers
//  (\Illuminate\Support\Collection::make: the namespace is dropped).
// ============================================================================
.include "ingot.inc"

SECTION_CSTRING
l_coll_name:   .asciz "Illuminate\\Support\\Collection"
l_coll_lcname: .asciz "illuminate\\support\\collection"

ARRAY_CLASS ARRF_COLL, l_coll_name, l_coll_lcname, _collections_to_str, _collections_method, _collections_prop, _collections_construct

HELPER "collect", _collections_fn_collect
HELPER "Collection::make", _collections_fn_make
HELPER "Collection::wrap", _collections_fn_wrap
HELPER "Collection::empty", _collections_fn_empty
HELPER "Collection::times", _collections_fn_times
HELPER "Collection::range", _collections_fn_range
