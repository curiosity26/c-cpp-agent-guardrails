#include <cstdio>

#include "cutil.h"
#include "scenario.hpp"

int main(int argc, char** /*argv*/) {
  // argc (1) keeps the inputs opaque to the optimizer.
  const int result = scenario(argc);
  std::printf("scenario(%d) = %d\n", argc, result);
  return cutil_twice(argc) == 2 * argc ? 0 : 1;
}
