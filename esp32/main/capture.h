#ifndef WIFISDR_CAPTURE_H
#define WIFISDR_CAPTURE_H

#include <stdint.h>
#include <stdbool.h>
#include "link.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    CAPTURE_MODE_STANDBY     = 0,
    CAPTURE_MODE_LIVE_RADIO  = 1,
    CAPTURE_MODE_WALK_PINS   = 2,
    CAPTURE_MODE_RAW_COUNTER = 3,
    CAPTURE_MODE_FRAMED_RAMP = 4,
} capture_mode_t;

void capture_init(void);
void capture_set_mode(capture_mode_t mode);
capture_mode_t capture_get_mode(void);
void capture_set_pins(uint16_t pin_val);
void capture_start(void);
void capture_stop(void);
void capture_core0_run(void);
void capture_core1_run(void);

#ifdef __cplusplus
}
#endif

#endif /* WIFISDR_CAPTURE_H */
