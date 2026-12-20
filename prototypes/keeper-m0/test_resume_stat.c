#include <assert.h>
#include <stdbool.h>
#include <stdio.h>

const char *resume_original_home(void) { return "/tmp"; }

bool resume_parse_linux_stat(const char *buf, char *state_out, long *pgrp_out,
                             unsigned long long *start_ticks_out);

int main(void) {
    char state = '\0';
    long pgrp = 0;
    unsigned long long ticks = 0;

    // Truncated / malformed stat lines must never read past the NUL terminator.
    assert(!resume_parse_linux_stat("123 (foo)", &state, &pgrp, &ticks));
    assert(!resume_parse_linux_stat("123 (foo)X", &state, &pgrp, &ticks));
    assert(!resume_parse_linux_stat("123 (foo) ", &state, &pgrp, &ticks));
    assert(!resume_parse_linux_stat("123 no-parens", &state, &pgrp, &ticks));

    // Valid stat line with spaces and nested parentheses inside comm.
    assert(resume_parse_linux_stat(
        "123 (my (proc)) S 1 42 42 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 98765 0 0",
        &state, &pgrp, &ticks));
    assert(state == 'S');
    assert(pgrp == 42);
    assert(ticks == 98765ULL);

    puts("resume_io_stat_test: ok");
    return 0;
}
