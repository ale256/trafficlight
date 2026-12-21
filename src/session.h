// The rules every reader of the lights shares: where the state files live, what
// each light is called, and how a raw record becomes the colour you actually
// see. Both binaries link this, so a rule cannot come to mean one thing in the
// menu bar and another on your phone.

#import <Foundation/Foundation.h>

extern const NSTimeInterval kStaleAfter;   // "running" but silent this long = dead

NSString *StateDir(void);
NSString *NamesFile(void);
NSDictionary *Aliases(void);
NSString *AliasKey(NSString *path);

// What a light is called before you name it: the window's own title when the
// agent keeps one, else the directory it runs in.
NSString *DefaultName(NSDictionary *session);
// What the row shows: the name you gave it, else DefaultName.
NSString *DisplayName(NSDictionary *session);
NSString *Effective(NSString *raw, NSTimeInterval age);
NSInteger Rank(NSString *state);

// Every record in the state directory: decayed, named, and sorted by urgency.
// Read-only — pruning dead files belongs to the one process that owns them, not
// to everything that happens to look.
NSArray<NSDictionary *> *ReadSessions(void);
