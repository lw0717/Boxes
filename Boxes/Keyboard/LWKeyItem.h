//
//  WQXKeyItem.h
//  nc1020
//
//  Created by rainyx on 15/8/22.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "UIButton+LW.h"

typedef NS_ENUM(NSInteger, WQXCustomKeyCode) {
    kWQXCustomKeyCodeBegin = 0x1000,
    kWQXCustomKeyCodeSave,
    kWQXCustomKeyCodeLoad,
    kWQXCustomKeyCodeSeppdup,
    kWQXCustomKeyCodeSpeedReset,
    kWQXCustomKeyCodeSwitch,
    kWQXCustomKeyCodeMute
};

/// NC3000-only keys that have no distinct NC1020 keycode.  They are UI-level
/// codes translated to real matrix positions by nc3000_keymap.h; keep the
/// numeric values in sync with the `kNC3000KeyOverrides` table there.
typedef NS_ENUM(NSInteger, WQXNC3000KeyCode) {
    // Top row (matrix column 0, rows 0..7).
    kWQXNC3000KeyNetwork = 0x40,
    kWQXNC3000KeyPda,
    kWQXNC3000KeyCalculator,
    kWQXNC3000KeyTime,
    kWQXNC3000KeyPower,
    kWQXNC3000KeyEnglishChinese,
    kWQXNC3000KeyAhd,
    kWQXNC3000KeyCambridge,
    // Side / joystick keys.
    kWQXNC3000KeyRecord,
    kWQXNC3000KeyRepeat,
    kWQXNC3000KeyPauseVoice,
    kWQXNC3000KeyInfrared,
    kWQXNC3000KeyFollowRead
};

@interface LWKeyItem : NSObject

@property (nonatomic, copy) NSString *title;
@property (nonatomic, assign) NSInteger keyCode;
@property (nonatomic, assign) LWKeyButtonStyle buttonStyle;

- (instancetype)initWithTitle:(NSString *)title andKeyCode:(NSInteger)keyCode andButtonStyle:(LWKeyButtonStyle)style;

@end
