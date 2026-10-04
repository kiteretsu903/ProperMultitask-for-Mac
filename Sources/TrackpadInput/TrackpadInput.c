#include "TrackpadInput.h"
#include <stddef.h>
_Static_assert(sizeof(TaskbarMTTouch) == 96, "Unexpected touch ABI size");
_Static_assert(offsetof(TaskbarMTTouch, normalized) == 32, "Unexpected touch ABI offset");
