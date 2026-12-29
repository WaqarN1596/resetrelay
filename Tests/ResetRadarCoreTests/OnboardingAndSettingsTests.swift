import XCTest
@testable import ResetRadarCore

final class OnboardingAndSettingsTests: XCTestCase {

    func testRelayOwnerTokenGeneratorProducesStrongURLSafeUniqueTokens() {
        let t1 = RelayOwnerTokenGenerator.generate(byteCount: 32)
        let t2 = RelayOwnerTokenGenerator.generate(byteCount: 32)

        XCTAssertNotEqual(t1, t2)
        XCTAssertEqual(t1.count, 43) // 32 bytes base64url without '=' padding
        XCTAssertEqual(t2.count, 43)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        XCTAssertTrue(t1.unicodeScalars.allSatisfy { allowed.contains($0) })
        XCTAssertFalse(t1.contains("="))
        XCTAssertFalse(t1.contains("+"))
        XCTAssertFalse(t1.contains("/"))

        // Enforces minimum safe byte count even if smaller value passed
        let minToken = RelayOwnerTokenGenerator.generate(byteCount: 4)
        XCTAssertGreaterThanOrEqual(minToken.count, 32)
    }

    func testNewUsersSeeOnboardingWhileUpgradingUsersDoNot() throws {
        // Fresh default UserPreferences -> onboarding NOT yet completed
        let freshPrefs = UserPreferences()
        XCTAssertFalse(freshPrefs.hasCompletedOnboarding)
        XCTAssertTrue(OnboardingStep.shouldAutoShow(
            hasSavedPreferences: false,
            hasCompletedInitialSync: false,
            preferences: freshPrefs
        ))

        // Upgraded user with existing saved preferences JSON missing onboarding key -> decodes as completed
        let legacyJSON = #"{"idlePollIntervalSeconds": 180}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        XCTAssertTrue(decodedLegacy.hasCompletedOnboarding)
        XCTAssertFalse(OnboardingStep.shouldAutoShow(
            hasSavedPreferences: true,
            hasCompletedInitialSync: false,
            preferences: decodedLegacy
        ))

        // Existing user with completed initial sync -> never auto-shows onboarding
        XCTAssertFalse(OnboardingStep.shouldAutoShow(
            hasSavedPreferences: false,
            hasCompletedInitialSync: true,
            preferences: freshPrefs
        ))

        // Explicit saved false + no legacy flags -> auto-shows onboarding
        let explicitFalseJSON = #"{"hasCompletedOnboarding": false, "onboardingCurrentStep": "ownerToken"}"#.data(using: .utf8)!
        let explicit = try JSONDecoder().decode(UserPreferences.self, from: explicitFalseJSON)
        XCTAssertFalse(explicit.hasCompletedOnboarding)
        XCTAssertEqual(OnboardingStep.restore(from: explicit.onboardingCurrentStep), .ownerToken)
    }

    func testOnboardingFlowBranchingAndProgress() {
        XCTAssertEqual(OnboardingStep.welcome.nextStep(), .codex)
        XCTAssertEqual(OnboardingStep.codex.nextStep(), .macNotifications)
        XCTAssertEqual(OnboardingStep.macNotifications.nextStep(), .phonePersonal)
        XCTAssertEqual(OnboardingStep.phonePersonal.nextStep(), .relayChoice)

        // Deploy path goes through ownerToken -> relayConnectPair -> done
        XCTAssertEqual(OnboardingStep.relayChoice.nextStep(fromDeployPath: true), .ownerToken)
        XCTAssertEqual(OnboardingStep.ownerToken.nextStep(), .relayConnectPair)
        XCTAssertEqual(OnboardingStep.relayConnectPair.nextStep(), .done)
        XCTAssertEqual(OnboardingStep.relayConnectPair.previousStep(cameFromDeploy: true), .ownerToken)
        XCTAssertEqual(OnboardingStep.relayConnectPair.previousStep(cameFromDeploy: false), .relayChoice)

        // Skip relay goes straight to done
        XCTAssertEqual(OnboardingStep.relayChoice.nextStep(fromDeployPath: false), .done)

        // Progress increases monotonically from welcome to done
        XCTAssertLessThan(OnboardingStep.welcome.progressFraction, OnboardingStep.done.progressFraction)
        XCTAssertEqual(OnboardingStep.done.progressFraction, 1.0, accuracy: 0.0001)
        XCTAssertEqual(OnboardingStep.restore(from: "nonexistent"), .welcome)
    }

    func testPendingOwnerTokenDoesNotOverwriteConnectedRelayCredentials() {
        var creds = RelayCredentialState(
            activeOwnerToken: "existing-connected-token-1234567890",
            pendingOwnerToken: "",
            isConnected: true
        )

        // Generating and regenerating pending token leaves active credential untouched
        creds.setGeneratedPendingToken("pending-token-first-1234567890")
        creds.setGeneratedPendingToken("pending-token-second-1234567890")
        XCTAssertEqual(creds.activeOwnerToken, "existing-connected-token-1234567890")
        XCTAssertEqual(creds.pendingOwnerToken, "pending-token-second-1234567890")
        XCTAssertTrue(creds.isConnected)

        // Connecting with preferPending selects pending; re-verifying existing uses active
        XCTAssertEqual(creds.tokenForConnect(preferPending: true), "pending-token-second-1234567890")
        XCTAssertEqual(creds.tokenForConnect(preferPending: false), "existing-connected-token-1234567890")

        // Only after successful verification does promotion occur
        creds.promotePendingAfterVerifiedConnect()
        XCTAssertEqual(creds.activeOwnerToken, "pending-token-second-1234567890")
        XCTAssertEqual(creds.pendingOwnerToken, "")
        XCTAssertTrue(creds.isConnected)
    }

    func testSubscriptionPlanInferenceAndFreshAutoRedemptionDefault() throws {
        // Fresh installation defaults: auto-redemption MUST be disabled & plan auto-selectable
        let fresh = UserPreferences()
        XCTAssertFalse(fresh.autoRedemptionEnabled)
        XCTAssertFalse(fresh.subscriptionPlanManuallySet)
        XCTAssertEqual(fresh.selectedPlan, .any)

        XCTAssertEqual(SubscriptionPlan.infer(fromAccountPlanType: "pro"), .pro)
        XCTAssertEqual(SubscriptionPlan.infer(fromAccountPlanType: "ChatGPT Plus"), .plus)
        XCTAssertEqual(SubscriptionPlan.infer(fromAccountPlanType: "team"), .team)
        XCTAssertEqual(SubscriptionPlan.infer(fromAccountPlanType: "enterprise"), .enterprise)
        XCTAssertEqual(SubscriptionPlan.infer(fromAccountPlanType: "chatgpt_work"), .work)
        XCTAssertNil(SubscriptionPlan.infer(fromAccountPlanType: nil))
        XCTAssertNil(SubscriptionPlan.infer(fromAccountPlanType: "unknown_tier"))

        // Legacy saved manual plan choice preserves manual override flag
        let manualLegacy = #"{"selectedPlan": "plus"}"#.data(using: .utf8)!
        let decodedManual = try JSONDecoder().decode(UserPreferences.self, from: manualLegacy)
        XCTAssertEqual(decodedManual.selectedPlan, .plus)
        XCTAssertTrue(decodedManual.subscriptionPlanManuallySet)

        // Legacy "any" allows auto-selection when Codex connects
        let anyLegacy = #"{"selectedPlan": "any"}"#.data(using: .utf8)!
        let decodedAny = try JSONDecoder().decode(UserPreferences.self, from: anyLegacy)
        XCTAssertEqual(decodedAny.selectedPlan, .any)
        XCTAssertFalse(decodedAny.subscriptionPlanManuallySet)
    }
}
