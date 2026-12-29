#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
NS_SWIFT_SENDABLE
@interface PhoneExchange : NSObject
- (nullable NSData *)performRequest:(NSData *)payload;
- (nullable NSData *)performOwnerRequest:(NSData *)payload expires:(NSDate *)expires;
- (void)cancel;
@end
NS_ASSUME_NONNULL_END
