//
//  LWWQXLCDView.h
//  nc1020
//
//  Created by eric on 15/8/20.
//  Copyright (c) 2015年 rainyx. All rights reserved.
//


#import <UIKit/UIKit.h>

@class LWWQXMachineBackend;

@interface LWWQXLCDView : UIView

/// The machine backend that supplies the LCD buffer.  Drawing is skipped
/// while it is nil (e.g. before a backend is assigned).
@property (nonatomic, strong) LWWQXMachineBackend *backend;

@end
