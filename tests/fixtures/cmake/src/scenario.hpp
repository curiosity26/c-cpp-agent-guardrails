#pragma once

// The tests replace scenario.cpp to inject bugs. main() prints the result but
// never checks it, so only a sanitizer or a hardening assertion can fail the test.
int scenario(int n);
