//
//  ReviewPromptTracker.swift
//  DropSqueeze
//
//  Created by lijianzhong on 2026/12/12.
//

import Foundation
import StoreKit

/// Tracks successful space-saving compressions and triggers the system App Store
/// review prompt on the user's third "aha" moment for the current app version.
@MainActor
final class ReviewPromptTracker {
    nonisolated static let defaultThreshold = 3
    private static let ahaMomentCountKey = "reviewAhaMomentCount"
    private static let lastPromptedVersionKey = "lastReviewPromptVersion"

    private let defaults: UserDefaults
    private let threshold: Int
    private let currentVersion: () -> String
    private let requestReview: () -> Void
    private let delayNanoseconds: UInt64
    private var scheduledPromptTask: Task<Void, Never>?

    deinit {
        scheduledPromptTask?.cancel()
    }

    init(
        defaults: UserDefaults = .standard,
        threshold: Int = ReviewPromptTracker.defaultThreshold,
        delayNanoseconds: UInt64 = 1_000_000_000,
        currentVersion: @escaping () -> String = {
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        },
        requestReview: @escaping () -> Void = {
            SKStoreReviewController.requestReview()
        }
    ) {
        self.defaults = defaults
        self.threshold = max(1, threshold)
        self.delayNanoseconds = delayNanoseconds
        self.currentVersion = currentVersion
        self.requestReview = requestReview
    }

    var ahaMomentCount: Int {
        defaults.integer(forKey: Self.ahaMomentCountKey)
    }

    var lastPromptedVersion: String? {
        defaults.string(forKey: Self.lastPromptedVersionKey)
    }

    func cancelPendingPrompt() {
        scheduledPromptTask?.cancel()
        scheduledPromptTask = nil
    }

    /// Records a compression completion that saved space and requests a system review
    /// once the threshold is reached (at most once per app version).
    @discardableResult
    func recordCompressionAhaMoment(
        savedBytes: Int64,
        isPaywallPresented: @autoclosure @escaping () -> Bool
    ) -> Bool {
        guard savedBytes > 0 else { return false }

        let nextCount = ahaMomentCount + 1
        defaults.set(nextCount, forKey: Self.ahaMomentCountKey)

        let version = currentVersion()
        guard nextCount >= threshold,
              lastPromptedVersion != version,
              !isPaywallPresented() else {
            return false
        }

        scheduleReviewPrompt(version: version, isPaywallPresented: isPaywallPresented)
        return true
    }

    private func scheduleReviewPrompt(version: String, isPaywallPresented: @escaping () -> Bool) {
        scheduledPromptTask?.cancel()
        if delayNanoseconds == 0 {
            defaults.set(version, forKey: Self.lastPromptedVersionKey)
            requestReview()
            return
        }
        let delay = delayNanoseconds
        scheduledPromptTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, !isPaywallPresented(),
                  self.lastPromptedVersion != version else { return }
            self.defaults.set(version, forKey: Self.lastPromptedVersionKey)
            self.requestReview()
        }
    }
}
