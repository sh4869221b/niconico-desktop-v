/* Hosted diagnostic only. Appended to the private pinned collector translation
 * unit to identify a range at the fault, without acquiring the collector lock
 * again, dereferencing the faulting address, or changing any root or handler.
 * Interpret the result only for a collection while the world is stopped. */
const char *visitor_gc_region(void *p) {
    for (size_t i = 0; i < n_root_sets; ++i) {
        if (ADDR_INSIDE((ptr_t)p, GC_static_roots[i].r_start, GC_static_roots[i].r_end))
            return GC_static_roots[i].r_tmp ? "temporary-root" : "permanent-root";
    }
    for (size_t i = 0; i < GC_n_heap_sects; ++i) {
        ptr_t base = GC_heap_sects[i].hs_start;
        if (ADDR_INSIDE((ptr_t)p, base, base + GC_heap_sects[i].hs_bytes)) return "heap";
    }
    return "other";
}
