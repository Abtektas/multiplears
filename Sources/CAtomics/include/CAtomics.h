#ifndef MULTIPLEARS_CATOMICS_H
#define MULTIPLEARS_CATOMICS_H

#include <stdint.h>

// Lock-free 64-bit cell shared between the audio threads and the control thread.
typedef struct mp_cell mp_cell;

mp_cell *_Nonnull mp_cell_create(uint64_t value);
void mp_cell_destroy(mp_cell *_Nonnull cell);
uint64_t mp_cell_load(const mp_cell *_Nonnull cell);
void mp_cell_store(mp_cell *_Nonnull cell, uint64_t value);
void mp_cell_add(mp_cell *_Nonnull cell, uint64_t value);

#endif
