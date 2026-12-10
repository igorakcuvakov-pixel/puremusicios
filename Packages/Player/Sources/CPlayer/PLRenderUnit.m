// AUv3-эффект в процессе. Всё, что не рендер, — здесь; рендер-блок захватывает только pl_state * и зовёт C.
#import "PLRenderUnit.h"

@implementation PLRenderUnit {
    AUAudioUnitBus *_inputBus;
    AUAudioUnitBus *_outputBus;
    AUAudioUnitBusArray *_inputBusArray;
    AUAudioUnitBusArray *_outputBusArray;
    pl_state *_state;
}

+ (AudioComponentDescription)componentDescription {
    AudioComponentDescription d = {0};
    d.componentType = kAudioUnitType_Effect;
    d.componentSubType = 'plEQ';
    d.componentManufacturer = 'Plst';
    return d;
}

+ (void)registerOnce {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [AUAudioUnit registerSubclass:self asComponentDescription:[self componentDescription]
                                 name:@"Plastinka: Render" version:1];
    });
}

- (nullable instancetype)initWithComponentDescription:(AudioComponentDescription)description
                                              options:(AudioComponentInstantiationOptions)options
                                                error:(NSError **)outError {
    self = [super initWithComponentDescription:description options:options error:outError];
    if (!self) return nil;
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    _inputBus = [[AUAudioUnitBus alloc] initWithFormat:format error:outError];
    _outputBus = [[AUAudioUnitBus alloc] initWithFormat:format error:outError];
    if (!_inputBus || !_outputBus) return nil;
    _inputBus.maximumChannelCount = PL_MAX_CHANNELS;
    _outputBus.maximumChannelCount = PL_MAX_CHANNELS;
    _inputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeInput
                                                             busses:@[_inputBus]];
    _outputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeOutput
                                                              busses:@[_outputBus]];
    _state = pl_state_create();
    if (!_state) return nil;
    self.maximumFramesToRender = 4096;
    return self;
}

- (void)dealloc {
    pl_state_destroy(_state);
}

- (pl_state *)state { return _state; }

- (AUAudioUnitBusArray *)inputBusses { return _inputBusArray; }
- (AUAudioUnitBusArray *)outputBusses { return _outputBusArray; }

- (BOOL)allocateRenderResourcesAndReturnError:(NSError **)outError {
    if (![super allocateRenderResourcesAndReturnError:outError]) return NO;
    AVAudioFormat *in = _inputBus.format, *out = _outputBus.format;
    if (in.channelCount != out.channelCount || in.sampleRate != out.sampleRate ||
        !pl_state_configure(_state, out.sampleRate, (int)out.channelCount, self.maximumFramesToRender)) {
        if (outError) *outError = [NSError errorWithDomain:NSOSStatusErrorDomain
                                                      code:kAudioUnitErr_FormatNotSupported userInfo:nil];
        [super deallocateRenderResources];
        return NO;
    }
    return YES;
}

- (AUInternalRenderBlock)internalRenderBlock {
    pl_state *state = _state;
    return ^AUAudioUnitStatus(AudioUnitRenderActionFlags *actionFlags, const AudioTimeStamp *timestamp,
                              AUAudioFrameCount frameCount, NSInteger outputBusNumber, AudioBufferList *outputData,
                              const AURenderEvent *realtimeEventListHead, AURenderPullInputBlock pullInputBlock) {
        (void)actionFlags;
        (void)outputBusNumber;
        (void)realtimeEventListHead;
        return pl_render(state, timestamp, frameCount, outputData, pullInputBlock);
    };
}

@end
