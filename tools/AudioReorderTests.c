// Copyright © 2026 xnpty
// Feed already-decoded test entries to the production reorder window.
// No receiver, network, speaker, or paired device is involved.
#include <time.h>
#include <stdint.h>
static uint64_t instant = 1000000000;
#define clock_gettime_nsec_np(clock) instant
#include "raop_buffer.c"
#undef clock_gettime_nsec_np

static void put(raop_buffer_t *buffer, uint16_t sequence) {
    raop_buffer_entry_t *packet = &buffer->entries[sequence % RAOP_BUFFER_LENGTH];
    packet->filled = 1;
    packet->seqnum = sequence;
    packet->timestamp = (uint32_t)sequence * 480u;
    packet->payload_size = 1;
    packet->payload_data = malloc(1);
    if (seqnum_cmp(sequence, buffer->last_seqnum) > 0) buffer->last_seqnum = sequence;
}
static int pull(raop_buffer_t *buffer, int no_resend) {
    unsigned size;
    uint64_t timestamp;
    void *samples = raop_buffer_dequeue(buffer, &size, &timestamp, no_resend);
    if (!samples) return -1;
    free(samples);
    assert(size == 1);
    return (int)(timestamp / 480);
}
int main(void) {
    raop_buffer_t buffer = {0};
    raop_buffer_flush(&buffer, 65534);
    put(&buffer, 65535);
    assert(pull(&buffer, 0) == -1);
    instant += 27000000;
    assert(pull(&buffer, 0) == -1);
    put(&buffer, 65534);
    assert(pull(&buffer, 0) == 65534);
    assert(pull(&buffer, 0) == 65535);
    put(&buffer, 0);
    assert(pull(&buffer, 0) == 0);
    put(&buffer, 2);
    assert(pull(&buffer, 0) == -1);
    put(&buffer, 3);
    instant += 28000000;
    assert(pull(&buffer, 0) == 2);
    assert(pull(&buffer, 0) == 3);
    assert(pull(&buffer, 0) == -1);
    put(&buffer, 6);
    assert(pull(&buffer, 1) == 6);
    put(&buffer, 8);
    assert(pull(&buffer, 0) == -1);
    raop_buffer_flush(&buffer, 100);
    raop_buffer_flush(&buffer, 100);
    instant += 50000000;
    put(&buffer, 101);
    assert(pull(&buffer, 0) == -1);
    assert(pull(&buffer, 1) == 101);
    raop_buffer_flush(&buffer, -1);
    puts("PASS   Audio retransmission, 28 ms deadline, sequence wrap, missing packets and repeat flush");
    return 0;
}
