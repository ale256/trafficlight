// `tl serve` — the same lights, on your phone.
//
// A local HTTP server that streams the state directory to a browser over
// server-sent events. Opt-in and explicit: nothing starts it but you, it binds
// the local network only, and it is the one part of TrafficLight that opens a
// socket at all.

#import <Foundation/Foundation.h>

int ServeCommand(NSDictionary *opt);
