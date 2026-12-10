// Жизнь измерителя вне аудиопотока: отдельный экземпляр для тестов и доступ к измерителю узла.
#include "pl_internal.h"
#include <stdlib.h>

pl_meter *pl_meter_create(void) { return calloc(1, sizeof(pl_meter)); }

void pl_meter_destroy(pl_meter *m) { free(m); }

pl_meter *pl_state_meter(pl_state *s) { return &s->meter; }
