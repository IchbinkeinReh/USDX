// Objective-C-Ausnahmen kann Swift nicht fangen; manche Rahmenwerke werfen
// sie trotzdem. So etwa INPreferences, wenn der App die Siri-Berechtigung
// fehlt (unsigniert neu signiert, LiveContainer, AltStore ohne Siri).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Fuehrt `block` aus; wirft er eine Objective-C-Ausnahme, kommt sie zurueck
/// statt die App zu beenden.
NSException * _Nullable Ausnahme_versuche(NS_NOESCAPE void (^block)(void));

NS_ASSUME_NONNULL_END
