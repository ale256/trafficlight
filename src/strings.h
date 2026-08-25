// Interface strings. English is the source language and lives inline at each
// call site; TLStr() swaps in a translation when the system asks for one, and
// returns the English untouched when it doesn't. So a missing translation is a
// non-event — you get English — and adding a language means adding one table.
//
//   TL_LANG=zh ./build/trafficlight   forces a language, ignoring the system

#import <Foundation/Foundation.h>

NSString *TLStr(NSString *english);
