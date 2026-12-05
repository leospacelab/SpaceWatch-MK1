# Touch Calibration Reference - T-Display-S3

## Calibrated Touch Mapping

This file contains the corrected touch calibration values for the T-Display-S3 device.

### Device Specifications
- **Screen Resolution**: 320x170 pixels
- **Touch Rotation**: 1 (landscape)
- **Screen Size (pixels)**: Width=320, Height=170

### Raw Touch Data Ranges
- **X_raw**: 10-151
- **Y_raw**: 0-310

### Calibration Points (Tested)
| Position | Raw X | Raw Y | Expected Screen | Notes |
|----------|-------|-------|-----------------|-------|
| Top-Left | 151 | 11 | (0, 0) | |
| Top-Right | 146 | 304 | (319, 0) | |
| Bottom-Left | 36 | 6 | (0, 169) | |
| Bottom-Right | 10 | 307 | (319, 169) | |
| Center | 82 | 150 | (160, 85) | |

### Correct Mapping Formula

```cpp
// Convert raw touch coordinates to screen coordinates
int16_t px = map(y[i], 0, 310, 0, 319);      // Y_raw -> X_screen
int16_t py = map(x[i], 10, 151, 169, 0);     // X_raw -> Y_screen (inverted)

// Clamp to screen bounds
if (px < 0) px = 0;
if (px >= 320) px = 319;
if (py < 0) py = 0;
if (py >= 170) py = 169;
```

### Key Points
1. **X and Y are SWAPPED**: Raw X becomes screen Y, Raw Y becomes screen X
2. **Y is INVERTED**: Raw X (10-151) maps to screen Y (169-0), not (0-169)
3. **Full Range Used**: X_raw uses 10-151 (not 0-320) to get full screen coverage

### Touch Libraries
- **Primary**: CST328 (TouchDrvCSTXXX)
- **Fallback**: CST816 (TouchDrvCSTXXX)
- **Header**: `<TouchDrvCSTXXX.hpp>`

### Pin Configuration
- **I2C SDA**: GPIO 18 (PIN_IIC_SDA)
- **I2C SCL**: GPIO 17 (PIN_IIC_SCL)
- **Touch Reset**: GPIO 21 (PIN_TOUCH_RES)
- **Touch Interrupt**: GPIO 16 (PIN_TOUCH_INT)
- **Power On**: GPIO 15 (PIN_POWER_ON)

### Usage in Code

```cpp
#include <TouchDrvCSTXXX.hpp>
TouchDrvCSTXXX touch;

// Initialize
touch.setPins(PIN_TOUCH_RES, PIN_TOUCH_INT);
if (!touch.begin(Wire, CST328_SLAVE_ADDRESS, PIN_IIC_SDA, PIN_IIC_SCL)) {
    // Try CST816 as fallback
    touch.begin(Wire, CST816_SLAVE_ADDRESS, PIN_IIC_SDA, PIN_IIC_SCL);
}
touch.disableAutoSleep();

// Read touch
int16_t x[5], y[5];
uint8_t touched = touch.getPoint(x, y, touch.getSupportTouchPoint());

// Map coordinates
if (touched) {
    for (uint8_t i = 0; i < touched; i++) {
        int16_t px = map(y[i], 0, 310, 0, 319);
        int16_t py = map(x[i], 10, 151, 169, 0);
    }
}
```

### Notes for Future Development
- This calibration is specific to the T-Display-S3 hardware
- If replacing the touch panel, recalibration may be needed
- Test points: corners and center are critical for accuracy
- Serial output can be used for live calibration verification
