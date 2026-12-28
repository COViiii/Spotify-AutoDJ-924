#import "SGAutoplayRecovery.h"

@implementation SGAutoplayRecovery {
    NSArray *_occurrence;
    NSUInteger _generation;
    BOOL _spent;
}

- (void)cancel {
    _generation++;
    _waiting = NO;
}

- (BOOL)valid:(NSUInteger)generation {
    if (!_waiting || _generation != generation) return NO;
    if (self.current(_occurrence)) return YES;
    [self cancel];
    return NO;
}

- (void)observe:(NSArray *)key playing:(BOOL)active populated:(BOOL)populated {
    if (![_occurrence isEqual:key]) {
        [self cancel];
        _occurrence = [key copy];
        _spent = NO;
    }
    // Once the listener has had a queue, clearing it is their choice.
    if (populated) _spent = YES;
    if (!_occurrence || populated || !active) { [self cancel]; return; }
    if (_spent || _waiting) return;
    _waiting = YES;
    NSUInteger generation = ++_generation;
    __weak typeof(self) weak = self;
    // Leave room for Spotify to resolve a normal continuation, including
    // the second, longer queue update seen after a fresh sign-in.
    self.after(8, ^{
        SGAutoplayRecovery *owner = weak;
        if (![owner valid:generation]) return;
        [owner check:generation];
    });
    self.after(30, ^{
        SGAutoplayRecovery *owner = weak;
        if (owner && owner->_generation == generation) [owner cancel];
    });
}

- (void)check:(NSUInteger)generation {
    __weak typeof(self) weak = self;
    __block BOOL received = NO;
    self.readQueue(^(BOOL empty, NSString *revision) {
        SGAutoplayRecovery *owner = weak;
        if (received || ![owner valid:generation]) return;
        received = YES;
        // An absent response, uncertain queue, or failed network attempt is
        // never retried in a loop. A new track creates a new opportunity.
        owner->_spent = YES;
        if (!empty) { [owner cancel]; return; }
        NSString *before = [revision copy];
        __block BOOL resolved = NO;
        owner.request(^BOOL{ return [weak valid:generation]; }, ^(NSString *song) {
            SGAutoplayRecovery *live = weak;
            if (resolved || ![live valid:generation]) return;
            resolved = YES;
            if (!song.length) { [live cancel]; return; }
            live.readQueue(^(BOOL stillEmpty, NSString *now) {
                SGAutoplayRecovery *last = weak;
                if (![last valid:generation]) return;
                [last cancel];  // Spend before calling Spotify, even if it replies synchronously.
                if (stillEmpty && (before == now || [before isEqual:now])) last.append(song);
            });
        });
    });
}
@end
