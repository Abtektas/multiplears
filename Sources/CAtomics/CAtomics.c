#include "CAtomics.h"

#include <stdatomic.h>
#include <stdlib.h>

struct mp_cell {
    _Atomic uint64_t value;
};

mp_cell *mp_cell_create(uint64_t value) {
    mp_cell *cell = malloc(sizeof(mp_cell));
    if (cell == NULL) abort();
    atomic_init(&cell->value, value);
    return cell;
}

void mp_cell_destroy(mp_cell *cell) { free(cell); }

uint64_t mp_cell_load(const mp_cell *cell) {
    return atomic_load_explicit(&((mp_cell *)cell)->value, memory_order_acquire);
}

void mp_cell_store(mp_cell *cell, uint64_t value) {
    atomic_store_explicit(&cell->value, value, memory_order_release);
}

void mp_cell_add(mp_cell *cell, uint64_t value) {
    atomic_fetch_add_explicit(&cell->value, value, memory_order_acq_rel);
}
