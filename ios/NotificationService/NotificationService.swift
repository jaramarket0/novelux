// Shows the picture (e.g. the book cover) on iPhone push notifications.
//
// Pushes from the HuxNovel backend carry an image URL and `mutable-content`;
// iOS hands them to this extension, which downloads the picture and attaches
// it before the banner appears. Firebase does the downloading.
import UserNotifications
import FirebaseMessaging

class NotificationService: UNNotificationServiceExtension {
  var contentHandler: ((UNNotificationContent) -> Void)?
  var bestAttemptContent: UNMutableNotificationContent?

  override func didReceive(_ request: UNNotificationRequest,
                           withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
    self.contentHandler = contentHandler
    bestAttemptContent = request.content.mutableCopy() as? UNMutableNotificationContent
    guard let content = bestAttemptContent else {
      contentHandler(request.content)
      return
    }
    Messaging.serviceExtension().populateNotificationContent(content, withContentHandler: contentHandler)
  }

  // Out of time (slow network): show the notification without the picture
  override func serviceExtensionTimeWillExpire() {
    if let contentHandler = contentHandler, let content = bestAttemptContent {
      contentHandler(content)
    }
  }
}
