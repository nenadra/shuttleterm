//
//  ShuttleAttention.swift
//  ShuttleTerm
//
//  macOS notifications (UNUserNotificationCenter) and a Dock badge for each
//  terminal window that needs a response. Clicking a notification focuses that
//  window. Badge and notification APIs run off the main thread so this ad-hoc
//  signed app does not deadlock against usernoted/TCC at launch.
//

import AppKit
import UserNotifications

@objc(ShuttleAttention)
final class ShuttleAttention: NSObject, UNUserNotificationCenterDelegate {
    @objc static let shared = ShuttleAttention()

    private var pendingIds = Set<String>()
    private var postedIds = Set<String>()
    private var bannerPresented = Set<String>()
    private var pendingPayload: [String: (title: String, subtitle: String, body: String)] = [:]
    private var coalesceWork: [String: DispatchWorkItem] = [:]
    private let notifyQueue = DispatchQueue(label: "shuttleterm.attention.notify", qos: .userInitiated)
    private var didPrepare = false
    private var notifyReady = false
    private var queuedPosts: [(identifier: String, title: String, subtitle: String, body: String, count: Int)] = []
    private static let coalesceDelay: TimeInterval = 0.4

    private override init() {
        super.init()
    }

    @objc func prepare() {
        onMain { [weak self] in
            guard let self, !self.didPrepare else { return }
            self.didPrepare = true
            UNUserNotificationCenter.current().delegate = self
            self.notifyQueue.async { [weak self] in
                guard let self else { return }
                let center = UNUserNotificationCenter.current()
                center.getNotificationSettings { settings in
                    self.notifyQueue.async {
                        self.applyAuthorization(settings.authorizationStatus, center: center)
                    }
                }
                self.notifyQueue.asyncAfter(deadline: .now() + 2) {
                    guard !self.notifyReady else { return }
                    self.notifyReady = true
                    self.flushQueuedNotifications()
                }
            }
        }
    }

    private func applyAuthorization(_ status: UNAuthorizationStatus, center: UNUserNotificationCenter) {
        switch status {
        case .authorized, .provisional:
            notifyReady = true
            flushQueuedNotifications()
        case .denied:
            notifyReady = true
            queuedPosts.removeAll()
        case .notDetermined:
            center.requestAuthorization(options: [.badge, .alert]) { granted, _ in
                self.notifyQueue.async {
                    self.notifyReady = true
                    if granted {
                        self.flushQueuedNotifications()
                    } else {
                        self.queuedPosts.removeAll()
                    }
                }
            }
        default:
            notifyReady = true
            flushQueuedNotifications()
        }
    }

    func noteBell(from session: ShuttleTerminalSession) {
        onMain {
            if session.isRestoring { return }
            if session.suppressesAttention { return }
            if ShuttleAppLock.shared.isLocked {
                self.raiseLocked(session: session)
                return
            }
            if session.window.isKeyWindow && NSApp.isActive {
                NSSound.beep()
                return
            }
            if session.reportsBellAsAttention {
                self.raise(
                    session: session,
                    title: session.attentionTitle,
                    subtitle: "",
                    body: session.attentionBody
                )
            } else {
                NSSound.beep()
            }
        }
    }

    func noteNotify(from session: ShuttleTerminalSession, title: String? = nil, body: String? = nil) {
        onMain {
            if session.isRestoring { return }
            if session.suppressesAttention { return }
            if ShuttleAppLock.shared.isLocked {
                self.raiseLocked(session: session)
                return
            }
            if session.window.isKeyWindow && NSApp.isActive {
                return
            }
            self.raise(
                session: session,
                title: session.attentionTitle,
                subtitle: Self.resolvedSubtitle(title, session: session),
                body: Self.resolvedBody(body, session: session)
            )
        }
    }

    func noteBackgroundWait(from session: ShuttleTerminalSession) {
        onMain {
            if session.isRestoring { return }
            if session.suppressesAttention { return }
            if ShuttleAppLock.shared.isLocked {
                self.raiseLocked(session: session)
                return
            }
            self.raise(
                session: session,
                title: session.attentionTitle,
                subtitle: "",
                body: session.attentionBody
            )
        }
    }

    /// Window / host name always stays the banner title. OSC or terminal titles
    /// that differ from that name go in the subtitle so you can still see which
    /// window posted the macOS notification.
    private static func resolvedSubtitle(_ title: String?, session: ShuttleTerminalSession) -> String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return "" }
        if trimmed.caseInsensitiveCompare(session.attentionTitle) == .orderedSame {
            return ""
        }
        return trimmed
    }

    private static func resolvedBody(_ body: String?, session: ShuttleTerminalSession) -> String {
        let trimmed = body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? session.attentionBody : trimmed
    }

    private func raiseLocked(session: ShuttleTerminalSession) {
        let id = session.attentionId
        insertPending(id)
        refreshBadge()
        if postedIds.contains(id) { return }
        postedIds.insert(id)
        postWindowNotification(
            attentionId: id,
            title: session.attentionTitle,
            subtitle: "",
            body: session.attentionBody
        )
    }

    func clear(_ session: ShuttleTerminalSession) {
        onMain {
            self.drop(attentionId: session.attentionId)
        }
    }

    private func raise(session: ShuttleTerminalSession, title: String, subtitle: String, body: String) {
        if session.suppressesAttention { return }
        if session.window.isKeyWindow && NSApp.isActive { return }
        prepare()
        let id = session.attentionId
        insertPending(id)
        pendingPayload[id] = (title, subtitle, body)
        refreshBadge()
        // Bell, OSC notify, and an "Action Required" title often arrive
        // together. Collapse them into one banner, and do not post again
        // until this window is focused (or the wait is otherwise cleared).
        if postedIds.contains(id) { return }
        coalesceWork[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.coalesceWork[id] = nil
            guard self.pendingIds.contains(id) else { return }
            if session.window.isKeyWindow && NSApp.isActive {
                self.drop(attentionId: id)
                return
            }
            guard !self.postedIds.contains(id) else { return }
            self.postedIds.insert(id)
            let payload = self.pendingPayload[id] ?? (title, subtitle, body)
            NSApp.requestUserAttention(.informationalRequest)
            self.postWindowNotification(
                attentionId: id,
                title: payload.title,
                subtitle: payload.subtitle,
                body: payload.body
            )
        }
        coalesceWork[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.coalesceDelay, execute: work)
    }

    private func insertPending(_ id: String) {
        pendingIds.insert(id)
    }

    private func drop(attentionId: String) {
        coalesceWork[attentionId]?.cancel()
        coalesceWork[attentionId] = nil
        pendingPayload.removeValue(forKey: attentionId)
        pendingIds.remove(attentionId)
        postedIds.remove(attentionId)
        bannerPresented.remove(notificationIdentifier(attentionId))
        refreshBadge()
        removeWindowNotification(attentionId)
    }

    private func refreshBadge() {
        let count = pendingIds.count
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        NSApp.dockTile.display()
        notifyQueue.async {
            if #available(macOS 13.0, *) {
                UNUserNotificationCenter.current().setBadgeCount(count, withCompletionHandler: { _ in })
            }
        }
    }

    private func notificationIdentifier(_ attentionId: String) -> String {
        "shuttleterm.window.\(attentionId)"
    }

    private func postWindowNotification(attentionId: String, title: String, subtitle: String, body: String) {
        let count = pendingIds.count
        let identifier = notificationIdentifier(attentionId)
        notifyQueue.async {
            if !self.notifyReady {
                self.queuedPosts.removeAll { $0.identifier == identifier }
                self.queuedPosts.append((identifier, title, subtitle, body, count))
                return
            }
            self.deliverNotification(
                identifier: identifier,
                title: title,
                subtitle: subtitle,
                body: body,
                count: count
            )
        }
    }

    private func flushQueuedNotifications() {
        let queued = queuedPosts
        queuedPosts.removeAll()
        for item in queued {
            deliverNotification(
                identifier: item.identifier,
                title: item.title,
                subtitle: item.subtitle,
                body: item.body,
                count: item.count
            )
        }
    }

    private func deliverNotification(
        identifier: String,
        title: String,
        subtitle: String,
        body: String,
        count: Int
    ) {
        let content = UNMutableNotificationContent()
        content.title = title
        if !subtitle.isEmpty {
            content.subtitle = subtitle
        }
        content.body = body
        content.badge = NSNumber(value: count)
        content.sound = .default
        content.threadIdentifier = identifier
        if #available(macOS 12.0, *) {
            content.interruptionLevel = .active
        }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: { _ in })
    }

    private func removeWindowNotification(_ attentionId: String) {
        let identifier = notificationIdentifier(attentionId)
        let count = pendingIds.count
        notifyQueue.async {
            let center = UNUserNotificationCenter.current()
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            if #available(macOS 13.0, *) {
                center.setBadgeCount(count, withCompletionHandler: { _ in })
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let identifier = notification.request.identifier
        onMain {
            let attentionId = self.attentionId(from: identifier)
            if let session = ShuttleTerminalController.shared.session(attentionId: attentionId),
               session.window.isKeyWindow, NSApp.isActive {
                self.drop(attentionId: attentionId)
                completionHandler([])
                return
            }
            if self.bannerPresented.contains(identifier) {
                completionHandler([])
                return
            }
            self.bannerPresented.insert(identifier)
            completionHandler([.banner, .list, .sound])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let attentionId = attentionId(from: response.notification.request.identifier)
        onMain {
            if let session = ShuttleTerminalController.shared.session(attentionId: attentionId) {
                session.makeKeyAndOrderFront()
                self.clear(session)
            } else {
                self.drop(attentionId: attentionId)
            }
            completionHandler()
        }
    }

    private func attentionId(from identifier: String) -> String {
        let prefix = "shuttleterm.window."
        return identifier.hasPrefix(prefix)
            ? String(identifier.dropFirst(prefix.count))
            : identifier
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
}
