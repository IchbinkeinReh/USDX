#import "Ausnahme.h"

NSException * _Nullable Ausnahme_versuche(NS_NOESCAPE void (^block)(void)) {
    @try {
        block();
        return nil;
    } @catch (NSException *ausnahme) {
        return ausnahme;
    }
}
