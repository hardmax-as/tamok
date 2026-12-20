#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

extern int sim_seed(uint64_t seed);
extern const char *sim_failure_name(void);
extern uint32_t sim_failure_step(void);
extern int64_t sim_failure_ms(void);

// sim <first> <count>: runs every seed in the range and keeps going after a failure. Each seed is printed
// before it starts, so the supervisor can name the seed of a crash; a failure prints one FAIL line.
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    uint64_t first = strtoull(argv[1], NULL, 10), count = strtoull(argv[2], NULL, 10);
    uint64_t failed = 0;
    for (uint64_t i = 0; i < count; ++i) {
        uint64_t seed = first + i;
        printf("BEGIN %" PRIu64 "\n", seed);
        fflush(stdout);
        if (sim_seed(seed)) {
            ++failed;
            printf("FAIL %" PRIu64 " %s %u %" PRId64 "\n", seed, sim_failure_name(), sim_failure_step(), sim_failure_ms());
            fflush(stdout);
        }
    }
    printf("DONE %" PRIu64 " %" PRIu64 "\n", count, failed);
    fflush(stdout);
    return failed ? 1 : 0;
}
