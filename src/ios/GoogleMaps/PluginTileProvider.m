//
//  PluginTileProvider.m
//  cordova-googlemaps-plugin v2
//
//  Created by Masashi Katsumata.
//
//

#import "PluginTileProvider.h"

@implementation PluginTileProvider

CGRect tileRect;
CGRect debugRect;
UIFont *debugFont;
NSDictionary *debugAttributes;

- (id)initWithOptions:(NSDictionary *) options webView:(UIView *)webView{
    self = [super init];
    self.webView  = webView;
    //self.tileUrlFormat = [options objectForKey:@"tileUrlFormat"];
    //NSString *urlStr = [options objectForKey:@"wwwPath"];
  
  
    // Since ionic local server declines HTTP access for some reason,
    // replace URL with file path
    NSBundle *mainBundle = [NSBundle mainBundle];
    NSString *urlStr = [mainBundle pathForResource:@"www/cordova" ofType:@"js"];
    urlStr = [urlStr stringByReplacingOccurrencesOfString:@"/cordova.js" withString:@""];

    // ionic 4
    urlStr = [urlStr stringByReplacingOccurrencesOfString:@"http://localhost:8080" withString: urlStr];
    
    // ionic 5
    urlStr = [urlStr stringByReplacingOccurrencesOfString:@"ionic://localhost" withString: urlStr];
    self.wwwPath = urlStr;
  
  
    if ([options objectForKey:@"tileSize"]) {
        self.tileSize = [[options objectForKey:@"tileSize"] floatValue];
    } else {
        self.tileSize = 512.0f;
    }
    self.mapId = [options objectForKey:@"mapId"];
    self.pluginId = [options objectForKey:@"pluginId"];
    self.semaphore = dispatch_semaphore_create(0);
    self.tileUrlMap = [NSMutableDictionary dictionary];


    self.isDebug = NO;
    if ([[options objectForKey:@"debug"] boolValue]) {
      self.isDebug = YES;
      tileRect = CGRectMake(0, 0 , self.tileSize, self.tileSize);
      debugRect = CGRectMake(30, 30 , self.tileSize - 30, self.tileSize - 30);

      debugFont = [UIFont systemFontOfSize:30.0f];
      NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
      style.lineBreakMode = NSLineBreakByWordWrapping;

      debugAttributes = @{
          NSForegroundColorAttributeName : [UIColor redColor],
          NSFontAttributeName : debugFont,
          NSParagraphStyleAttributeName : style
      };
    }

    self.imgCache = [[NSCache alloc]init];
    self.imgCache.totalCostLimit = 3 * 1024 * 1024 * 1024; // 3MB = Cache for image
    self.executeQueue =  [NSOperationQueue new];

    return self;
}

- (void)execJS: (NSString *)jsString {
  if ([self.webView respondsToSelector:@selector(stringByEvaluatingJavaScriptFromString:)]) {
      [self.webView performSelector:@selector(stringByEvaluatingJavaScriptFromString:) withObject:jsString];
  } else if ([self.webView respondsToSelector:@selector(evaluateJavaScript:completionHandler:)]) {
      [self.webView performSelector:@selector(evaluateJavaScript:completionHandler:) withObject:jsString withObject:nil];
  }
}

- (void)onGetTileUrlFromJS:(NSString *)urlKey tileUrl:(NSString *)tileUrl {
    @synchronized (self.tileUrlMap) {
      [self.tileUrlMap setObject:tileUrl forKey:urlKey];
      dispatch_semaphore_signal(self.semaphore);
    }
}



- (void)requestTileForX:(NSUInteger)x   y:(NSUInteger)y    zoom:(NSUInteger)zoom    receiver:(id<GMSTileReceiver>)receiver {


  NSString *urlKey = [NSString stringWithFormat:@"%@-%@-%d-%d-%d",
                                self.mapId, self.pluginId, (int)x, (int)y, (int)zoom];

  @synchronized (self.semaphore) {

    [[NSOperationQueue mainQueue] addOperationWithBlock:^{

          // Execute the getTile() callback
          NSString* jsString = [NSString
                                stringWithFormat:@"javascript:cordova.fireDocumentEvent('%@-%@-tileoverlay', {key: \"%@\", x: %d, y: %d, zoom: %d});",
                                self.mapId, self.pluginId, urlKey, (int)x, (int)y, (int)zoom];

          [self execJS:jsString];


      }];
      dispatch_semaphore_wait(self.semaphore, dispatch_time(DISPATCH_TIME_NOW, (uint64_t)(10 * NSEC_PER_SEC))); // Maximum wait 10sec

  }
  NSString *urlStr = nil;
  @synchronized (self.tileUrlMap) {
    urlStr = [self.tileUrlMap objectForKey:urlKey];
    [self.tileUrlMap removeObjectForKey:urlKey];
  }
  NSString *originalUrlStr = urlStr;

  if (urlStr == nil || [urlStr containsString:@"(null)"]) {
    //-------------------------
    // No image tile
    //-------------------------
     if (self.isDebug) {
       UIImage *image = [self drawDebugInfoWithImage:nil
                                           x:x
                                           y:y
                                           zoom:zoom
                                           url: originalUrlStr];
       [receiver receiveTileWithX:x y:y zoom:zoom image:image];
     } else {
       [receiver receiveTileWithX:x y:y zoom:zoom image:kGMSTileLayerNoTile];
     }
    return;
  }

  if ([urlStr rangeOfString:@"data:image/"].location != NSNotFound &&
      [urlStr rangeOfString:@";base64,"].location != NSNotFound) {

    NSArray *tmp = [urlStr componentsSeparatedByString:@","];
    NSData *decodedData = [[NSData alloc] initWithBase64EncodedString:[tmp objectAtIndex:1] options:0];

    UIImage *image = [[UIImage alloc] initWithData:decodedData];
    if (image.size.width != self.tileSize || image.size.height != self.tileSize) {
      image = [image resize:self.tileSize height:self.tileSize];
    }
    image = [self normalizeTileImageForGoogleMaps:image];
    [receiver receiveTileWithX:x y:y zoom:zoom image:image];
    return;
  }

  NSRange range = [urlStr rangeOfString:@"http"];
  if (range.location == 0) {
      //-------------------------
      // http:// or https://
      //-------------------------
      [self downloadImageWithX:x y:y zoom:zoom url:[NSURL URLWithString:urlStr] receiver:receiver];
      return;
  }
  urlStr = [urlStr stringByReplacingOccurrencesOfString:@"file://" withString:@""];
  
  // ionic 4
  urlStr = [urlStr stringByReplacingOccurrencesOfString:@"http://localhost:8080" withString: self.wwwPath];
  
  // ionic 5
  urlStr = [urlStr stringByReplacingOccurrencesOfString:@"ionic://localhost" withString: self.wwwPath];
  
  if ([urlStr hasPrefix:@"http://"] || [urlStr hasPrefix:@"https://"]) {
      //-------------------------
      // http:// or https://
      //-------------------------
      [self downloadImageWithX:x y:y zoom:zoom url:[NSURL URLWithString:urlStr] receiver:receiver];
      return;
  } else {
      //-------------------------
      // Absolute file path
      //-------------------------
      urlStr = [NSString stringWithFormat:@"file://%@", urlStr];

      //-------------------------
      // file path
      //-------------------------
      urlStr = [urlStr stringByReplacingOccurrencesOfString:@"file://" withString:@""];

      NSFileManager *fileManager = [NSFileManager defaultManager];
      if (![fileManager fileExistsAtPath:urlStr]) {
         if (self.isDebug) {
           UIImage *image = [self drawDebugInfoWithImage:nil
                                               x:x
                                               y:y
                                               zoom:zoom
                                               url: originalUrlStr];
           [receiver receiveTileWithX:x y:y zoom:zoom image:image];
         } else {
           [receiver receiveTileWithX:x y:y zoom:zoom image:kGMSTileLayerNoTile];
         }
         return;
      }


      NSData *data = [[NSFileManager defaultManager] contentsAtPath:urlStr];
      CGFloat screenScale = [[UIScreen mainScreen] scale];
      UIImage *image = [UIImage imageWithData:data scale:screenScale];
      if (image != nil &&
          (image.size.width != self.tileSize || image.size.height != self.tileSize)) {

          image = [image resize:self.tileSize height:self.tileSize];
      }

      if (image != nil) {
         image = [self normalizeTileImageForGoogleMaps:image];
         if (self.isDebug) {
           image = [self drawDebugInfoWithImage:image
                                             x:x
                                             y:y
                                             zoom:zoom
                                             url: originalUrlStr];
           image = [self normalizeTileImageForGoogleMaps:image];
           [receiver receiveTileWithX:x y:y zoom:zoom image:image];
         } else {
           [receiver receiveTileWithX:x y:y zoom:zoom image:image];
         }
      } else {
         if (self.isDebug) {
           UIImage *image = [self drawDebugInfoWithImage:nil
                                               x:x
                                               y:y
                                               zoom:zoom
                                               url: originalUrlStr];
           [receiver receiveTileWithX:x y:y zoom:zoom image:image];
         } else {
           [receiver receiveTileWithX:x y:y zoom:zoom image:kGMSTileLayerNoTile];
         }
      }
      return;

  }


}

- (UIImage*)normalizeTileImageForGoogleMaps:(UIImage*)image {
      if (image == nil || image.CGImage == nil) {
        return image;
      }

      CGImageRef cgImage = image.CGImage;
      CGColorSpaceRef sourceColorSpace = CGImageGetColorSpace(cgImage);
      CGColorSpaceModel colorSpaceModel = sourceColorSpace ? CGColorSpaceGetModel(sourceColorSpace) : kCGColorSpaceModelUnknown;
      size_t bitsPerPixel = CGImageGetBitsPerPixel(cgImage);

      if (colorSpaceModel == kCGColorSpaceModelRGB && bitsPerPixel >= 24) {
        return image;
      }

      size_t width = CGImageGetWidth(cgImage);
      size_t height = CGImageGetHeight(cgImage);
      if (width == 0 || height == 0) {
        return image;
      }

      CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
      size_t bytesPerRow = width * 4;
      CGContextRef context = CGBitmapContextCreate(NULL,
                                                   width,
                                                   height,
                                                   8,
                                                   bytesPerRow,
                                                   colorSpace,
                                                   kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
      CGColorSpaceRelease(colorSpace);

      if (context == nil) {
        return image;
      }

      CGRect rect = CGRectMake(0, 0, width, height);
      CGContextClearRect(context, rect);
      CGContextDrawImage(context, rect, cgImage);

      CGImageRef normalizedCGImage = CGBitmapContextCreateImage(context);
      CGContextRelease(context);

      if (normalizedCGImage == nil) {
        return image;
      }

      UIImage *normalizedImage = [UIImage imageWithCGImage:normalizedCGImage
                                                     scale:image.scale
                                               orientation:image.imageOrientation];
      CGImageRelease(normalizedCGImage);

      return normalizedImage ?: image;
}

- (UIImage*)drawDebugInfoWithImage:(UIImage*)image x:(NSInteger)x y:(NSUInteger)y  zoom:(NSUInteger)zoom url:(NSString *)url {

      CGSize rectSize = CGSizeMake(self.tileSize, self.tileSize);
      UIGraphicsBeginImageContextWithOptions(rectSize, NO, 0.0f);
      CGContextRef context = UIGraphicsGetCurrentContext();

      if (image != nil) {
        [image drawInRect:tileRect];
        //CGContextDrawImage(context, tileRect, image.CGImage);
      }

      CGContextSetAllowsAntialiasing(context, true);
      CGContextSetStrokeColorWithColor(context, [UIColor redColor].CGColor);
      CGContextSetLineWidth(context, 2);
      CGContextMoveToPoint(context, self.tileSize, 0);
      CGContextAddLineToPoint(context, 0, 0);
      CGContextAddLineToPoint(context, 0, self.tileSize);
      CGContextStrokePath(context);

      if (url) {
        url = [NSString stringWithFormat:@"\n%@", url];
      } else {
        url = @"";
      }

      NSString *debugInfo = [NSString stringWithFormat:@"x = %d, y = %d, zoom = %d%@", (int)x, (int)y, (int)zoom, url];

      [debugInfo drawInRect:debugRect withAttributes:debugAttributes];

      UIImage *newImage = UIGraphicsGetImageFromCurrentImageContext();
      UIGraphicsEndImageContext();
      image = nil;
      return newImage;
}

- (void)downloadImageWithX:(NSUInteger)x y:(NSUInteger)y  zoom:(NSUInteger)zoom  url:(NSURL *)url receiver: (id<GMSTileReceiver>) receiver
{
  [self.executeQueue addOperationWithBlock:^{

    NSURLRequest *req = [NSURLRequest requestWithURL:url
                                         cachePolicy:NSURLRequestReturnCacheDataElseLoad
                                     timeoutInterval:5];
    NSCachedURLResponse *cachedResponse = [[NSURLCache sharedURLCache] cachedResponseForRequest:req];
    if (cachedResponse != nil) {
      UIImage *image = [[UIImage alloc] initWithData:cachedResponse.data];
      if (image) {
        image = [self normalizeTileImageForGoogleMaps:image];
        if (self.isDebug) {
          image = [self drawDebugInfoWithImage:image
                                             x:x
                                             y:y
                                             zoom:zoom
                                             url: url.absoluteString];
          image = [self normalizeTileImageForGoogleMaps:image];
        }
        [receiver receiveTileWithX:x y:y zoom:zoom image:image];
        return;
      }
    }

    NSString *uniqueKey = url.absoluteString;
    NSData *cache = [self.imgCache objectForKey:uniqueKey];
    if (cache != nil) {
      UIImage *image = [[UIImage alloc] initWithData:cache];
      if (image) {
        image = [self normalizeTileImageForGoogleMaps:image];
        if (self.isDebug) {
          image = [self drawDebugInfoWithImage:image
                                             x:x
                                             y:y
                                             zoom:zoom
                                             url: url.absoluteString];
          image = [self normalizeTileImageForGoogleMaps:image];
        }
        [receiver receiveTileWithX:x y:y zoom:zoom image:image];
        return;
      }
    }

    //-------------------------------------------------------------
    // Use NSURLSessionDataTask instead of [NSURLConnection sendAsynchronousRequest]
    // https://stackoverflow.com/a/20871647
    //-------------------------------------------------------------
    NSURLSessionConfiguration *sessionConfiguration = [NSURLSessionConfiguration defaultSessionConfiguration];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:sessionConfiguration];
    NSURLSessionDataTask *getTask = [session dataTaskWithRequest:req
                             completionHandler:^(NSData *data, NSURLResponse *res, NSError *error) {
                               [session finishTasksAndInvalidate];
                               if ( !error ) {
                                 [self.imgCache setObject:data forKey:uniqueKey cost:data.length];
                                 UIImage *image = [UIImage imageWithData:data];
                                 if (image) {
                                   image = [self normalizeTileImageForGoogleMaps:image];
                                   if (self.isDebug) {
                                     image = [self drawDebugInfoWithImage:image
                                                                         x:x
                                                                         y:y
                                                                         zoom:zoom
                                                                         url: url.absoluteString];
                                     image = [self normalizeTileImageForGoogleMaps:image];
                                   }
                                   [receiver receiveTileWithX:x y:y zoom:zoom image:image];
                                 } else if (self.isDebug) {
                                   UIImage *debugImage = [self drawDebugInfoWithImage:nil
                                                                             x:x
                                                                             y:y
                                                                             zoom:zoom
                                                                             url: url.absoluteString];
                                   [receiver receiveTileWithX:x y:y zoom:zoom image:debugImage];
                                 } else {
                                   [receiver receiveTileWithX:x y:y zoom:zoom image:kGMSTileLayerNoTile];
                                 }
                               } else {
                                 if (self.isDebug) {
                                   UIImage *image = [self drawDebugInfoWithImage:nil
                                                                       x:x
                                                                       y:y
                                                                       zoom:zoom
                                                                       url: url.absoluteString];
                                   [receiver receiveTileWithX:x y:y zoom:zoom image:image];
                                 } else {
                                   [receiver receiveTileWithX:x y:y zoom:zoom image:kGMSTileLayerNoTile];
                                 }
                               }

                            }];
    [getTask resume];
    //-------------------------------------------------------------
    // NSURLConnection sendAsynchronousRequest is deprecated.
    //-------------------------------------------------------------
/*
    [NSURLConnection sendAsynchronousRequest:req
                                       queue:self.executeQueue
                           completionHandler:^(NSURLResponse *res, NSData *data, NSError *error) {
                             if ( !error ) {
                               [self.imgCache setObject:data forKey:uniqueKey cost:data.length];
                               UIImage *image = [UIImage imageWithData:data];
                               [receiver receiveTileWithX:x y:y zoom:zoom image:image];
                             } else {
                               [receiver receiveTileWithX:x y:y zoom:zoom image:kGMSTileLayerNoTile];
                             }

                           }];
*/
  }];

}

@end
