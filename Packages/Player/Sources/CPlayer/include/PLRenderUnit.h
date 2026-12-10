#pragma once
// AUv3-эффект в процессе (план 10b): вход плеера → pl_render → выход. Рендер-блок зовёт только C.
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#include "pl_render.h"

NS_ASSUME_NONNULL_BEGIN

@interface PLRenderUnit : AUAudioUnit
/// Описание компонента: aufx / plEQ / Plst.
+ (AudioComponentDescription)componentDescription;
/// Зарегистрировать подкласс в процессе (один раз; повтор безвреден).
+ (void)registerOnce;
/// Состояние рендера: шкала, позиция, обработчик. Живёт, пока жив узел.
@property (nonatomic, readonly) pl_state *state;
@end

NS_ASSUME_NONNULL_END
