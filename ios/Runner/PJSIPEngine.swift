import Foundation
import UIKit
import Flutter
import CallKit
import Intents
import AVFoundation
import UserNotifications
import os

// MARK: - Journal

/// Les `print` n'apparaissent que dans la console Xcode : sur une app installée et réveillée
/// par un push, ils sont perdus. Cette fonction remplace `print` pour tout le module Runner
/// et écrit dans le journal système d'iOS, lisible depuis un Mac (app Console, ou
/// `idevicesyslog -p Runner`).
private let appLogger = Logger(subsystem: "fr.celya.celyavox", category: "app")

func print(_ items: Any..., separator: String = " ", terminator: String = "\n") {
    let message = items.map { "\($0)" }.joined(separator: separator)
    appLogger.notice("\(message, privacy: .public)")
}

// MARK: - Event bridge (natif -> Flutter, canal "voip_events")

/// Envoie les évènements au même format que la version Android
/// (voir lib/voip/voip_events.dart). Seuls les types connus de Dart doivent être émis.
final class VoipEventBridge {
    static let shared = VoipEventBridge()

    private var sink: FlutterEventSink?

    /// Flutter est abonné aux évènements.
    var hasListener: Bool { sink != nil }

    func setSink(_ sink: FlutterEventSink?) {
        self.sink = sink
        if sink != nil {
            // Flutter vient de s'abonner (ex. app lancée par un push puis ouverte) :
            // on lui renvoie l'état courant.
            PJSIPEngine.shared.replayStateToFlutter()
        }
    }

    func emit(_ event: [String: Any]) {
        let send = { [weak self] in
            guard let sink = self?.sink else {
                print("[VoipEventBridge] No Flutter listener, dropping event: \(event["type"] ?? "?")")
                return
            }
            sink(event)
        }
        if Thread.isMainThread { send() } else { DispatchQueue.main.async(execute: send) }
    }
}

// MARK: - Appels manqués

/// Notification locale « Appel reçu en absence » (même texte et même comportement qu'Android) :
/// appel entrant non décroché (sauf refus par l'utilisateur), ou push sans INVITE.
/// Un appui sur la notification ouvre l'historique des appels.
final class MissedCallNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MissedCallNotifier()

    private static let notificationType = "missed_call"

    /// Appui sur la notification avant que Flutter soit à l'écoute : rejoué à l'abonnement.
    private var pendingNavigateToHistory = false

    /// À appeler au lancement : le délégué doit être en place pour recevoir l'appui
    /// sur une notification qui lance l'app.
    func attach() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Demande l'autorisation d'afficher des notifications (une seule fois, app au premier plan).
    func requestAuthorizationIfNeeded() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                print("[MissedCall] Notification authorization granted=\(granted) error=\(error?.localizedDescription ?? "none")")
            }
        }
    }

    func show(callerId: String) {
        let content = UNMutableNotificationContent()
        content.title = "Appel reçu en absence"
        content.body = callerId.isEmpty ? "L'appel a été annulé" : callerId
        content.sound = .default
        content.userInfo = ["type": MissedCallNotifier.notificationType]
        let request = UNNotificationRequest(identifier: "missed_call_\(UUID().uuidString)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                print("[MissedCall] Notification failed: \(error.localizedDescription)")
            } else {
                print("[MissedCall] Missed call notification shown for \"\(callerId)\"")
            }
        }
    }

    /// Navigation vers l'historique demandée avant l'abonnement de Flutter.
    func consumePendingNavigation() -> Bool {
        let pending = pendingNavigateToHistory
        pendingNavigateToHistory = false
        return pending
    }

    // Affichée aussi quand l'app est au premier plan (comme sur Android).
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let type = response.notification.request.content.userInfo["type"] as? String
        if type == MissedCallNotifier.notificationType {
            DispatchQueue.main.async {
                if VoipEventBridge.shared.hasListener {
                    VoipEventBridge.shared.emit(["type": "navigate_to_call_history"])
                } else {
                    self.pendingNavigateToHistory = true
                }
            }
        }
        completionHandler()
    }
}

// MARK: - PJSIP engine

class PJSIPEngine {
    static let shared = PJSIPEngine()

    private var isInitialized = false
    private var isRegistered = false
    private var lastRegisteredDomain = ""

    /// Unregister demandé (app en arrière-plan / veille / réveil par push) mais reporté
    /// car un appel était en cours.
    private var unregisterPending = false

    /// Tâche d'arrière-plan qui laisse à iOS le temps d'envoyer le REGISTER Expires: 0
    /// avant de suspendre l'app.
    private var unregisterBgTask: UIBackgroundTaskIdentifier = .invalid

    /// Fin d'appel : l'unregister reporté part immédiatement. Si PJSIP compte encore
    /// l'appel terminé (pas encore libéré), on revérifie une fois après ce court délai.
    private let callReleaseRetryDelay: TimeInterval = 0.3
    /// Durée maximale de la tâche d'arrière-plan si le serveur ne répond pas.
    private let unregisterBgTimeout: TimeInterval = 10
    /// Après un push, délai au-delà duquel on se désenregistre si aucun appel n'est en cours.
    private let pushIdleTimeout: TimeInterval = 45

    /// Dernier état d'enregistrement envoyé à Flutter (rejoué à l'abonnement).
    private var lastRegistrationMessage: String?

    /// Un appel, indexé par son numéro d'appel PJSIP (callId, 0..3, réattribué en tourniquet).
    private struct CallInfo {
        let callId: Int
        var caller: CallerParts
        let isIncoming: Bool
        /// En-tête SIP Call-ID de l'INVITE (vide pour un appel sortant).
        var sipCallId: String = ""
        /// En-tête X-Push-Call-Id de l'INVITE (= "callId" du push), vide si absent.
        var pushCallId: String = ""
        var connected = false

        /// Champs appelant envoyés à Flutter (même format qu'Android).
        var callerFields: [String: Any] {
            return [
                "callerId": caller.display,
                "callerName": caller.name,
                "callerNumber": caller.number,
                "sipCallId": sipCallId,
                "pushCallId": pushCallId,
            ]
        }
    }

    /// Appelant extrait de l'INVITE : texte affiché, nom et numéro séparés.
    struct CallerParts {
        var display: String
        var name: String
        var number: String
    }
    private var calls: [Int: CallInfo] = [:]

    /// Appels raccrochés / refusés depuis le téléphone : pas de notification d'appel manqué.
    private var locallyEndedCalls = Set<Int>()

    /// Rappel lancé par iOS (journal des appels, CarPlay) en attente de l'enregistrement SIP.
    private var pendingSystemDial: (number: String, uuid: UUID)?
    /// Délai maximal d'attente de l'enregistrement SIP avant d'abandonner un rappel.
    private let systemDialRegisterTimeout: TimeInterval = 15

    init() {
        print("[PJSIPEngine] Initializing...")

        // Callbacks PJSIP (thread PJSIP) -> main thread.
        // Les chaînes C ne sont valides que pendant le callback : copie immédiate.
        PJSIPSetCallbacks(
            { statusCode, registeredFlag in
                DispatchQueue.main.async {
                    PJSIPEngine.shared.handleRegState(statusCode: Int(statusCode), registered: registeredFlag != 0)
                }
            },
            { callId, remoteInfoPtr, sipCallIdPtr, pushCallIdPtr in
                let remoteInfo = remoteInfoPtr.map { String(cString: $0) } ?? ""
                let sipCallId = sipCallIdPtr.map { String(cString: $0) } ?? ""
                let pushCallId = pushCallIdPtr.map { String(cString: $0) } ?? ""
                DispatchQueue.main.async {
                    PJSIPEngine.shared.handleIncomingCall(
                        callId: Int(callId), remoteInfo: remoteInfo,
                        sipCallId: sipCallId, pushCallId: pushCallId)
                }
            },
            { callId, state, lastStatus, statusTextPtr in
                let statusText = statusTextPtr.map { String(cString: $0) } ?? ""
                DispatchQueue.main.async {
                    PJSIPEngine.shared.handleCallState(
                        callId: Int(callId), state: state, lastStatus: Int(lastStatus), statusText: statusText)
                }
            }
        )

        // Qualité d'appel (écran « État de l'application ») : stockée côté natif pour
        // couvrir aussi les appels reçus par push quand Flutter n'est pas lancé.
        PJSIPSetCallQualityCallback { jsonPtr in
            guard let jsonPtr = jsonPtr else { return }
            let json = String(cString: jsonPtr)
            DispatchQueue.main.async {
                CallQualityStore.add(json: json)
            }
        }

        // Filet de sécurité natif : ne dépend pas de l'aller-retour vers Flutter,
        // qui peut ne pas aboutir avant la suspension de l'app.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            print("[PJSIPEngine] App entered background -> unregister")
            _ = PJSIPEngine.shared.unregister()
        }
    }

    // MARK: - Initialization

    @discardableResult
    func initializeEngine() -> Bool {
        if isInitialized {
            print("[PJSIPEngine] Already initialized")
            return true
        }

        print("[PJSIPEngine] Starting initialization...")

        let status = PJSIPInit()
        guard status == 0 else {
            print("[PJSIPEngine] ❌ PJSIPInit failed: \(status)")
            return false
        }

        print("[PJSIPEngine] ✓ Engine initialized successfully")
        isInitialized = true
        return true
    }

    // MARK: - Registration

    @discardableResult
    func register(username: String, password: String, domain: String, proxy: String = "") -> Bool {
        print("[PJSIPEngine] Registering: \(username)@\(domain)")

        // Retour au premier plan : annule tout unregister en attente.
        unregisterPending = false

        // Check if already registered to the same account
        let currentAccount = "\(username)@\(domain)"
        if isRegistered && lastRegisteredDomain == currentAccount {
            print("[PJSIPEngine] ⚠️ Already registered to \(currentAccount), skipping duplicate registration")
            if let message = lastRegistrationMessage {
                VoipEventBridge.shared.emit(["type": "registration", "message": message])
                // Déjà enregistré quand le push arrive : l'INVITE est attendu tout de suite.
                if message.hasPrefix("200") {
                    CallKitManager.shared.sipRegistered()
                }
            }
            return true
        }

        // If registered to different account, unregister first
        if isRegistered && lastRegisteredDomain != currentAccount {
            print("[PJSIPEngine] Unregistering previous account: \(lastRegisteredDomain)")
            let _ = unregister()
        }

        // Ensure initialized
        if !isInitialized {
            let _ = initializeEngine()
        }

        let status = PJSIPRegisterAccount(
            username,
            password,
            domain,
            proxy.isEmpty ? "" : proxy
        )

        guard status == 0 else {
            print("[PJSIPEngine] ❌ PJSIPRegisterAccount failed: \(status)")
            isRegistered = false
            return false
        }

        // Le résultat réel (200 OK, 401, 403...) arrive via handleRegState.
        print("[PJSIPEngine] ✓ REGISTER sent")
        isRegistered = true
        lastRegisteredDomain = currentAccount
        return true
    }

    /// Test réseau de l'écran « État de l'application » : envoie un vrai REGISTER, même si
    /// le compte est déjà enregistré (register() l'ignorerait). Le wrapper réutilise le
    /// compte existant (pjsua_acc_set_registration). Le résultat arrive par handleRegState.
    func forceRegister() -> Bool {
        let provisioning = ProvisioningManagerStub.shared
        guard let username = provisioning.getUsername(),
              let password = provisioning.getPassword(),
              let domain = provisioning.getDomain() else {
            print("[PJSIPEngine] forceRegister skipped: missing provisioning data")
            return false
        }
        if !isInitialized {
            let _ = initializeEngine()
        }
        let status = PJSIPRegisterAccount(username, password, domain, "")
        guard status == 0 else {
            print("[PJSIPEngine] ❌ forceRegister failed: \(status)")
            return false
        }
        isRegistered = true
        lastRegisteredDomain = "\(username)@\(domain)"
        return true
    }

    /// Enregistrement déclenché par un push VoIP. Si l'app est en arrière-plan,
    /// l'unregister sera envoyé automatiquement dès que plus aucun appel n'est en cours.
    func registerForIncomingPush() {
        let provisioning = ProvisioningManagerStub.shared
        guard let username = provisioning.getUsername(),
              let password = provisioning.getPassword(),
              let domain = provisioning.getDomain() else {
            print("[PJSIPEngine] Push register skipped: missing provisioning data")
            return
        }
        guard register(username: username, password: password, domain: domain) else { return }
        if UIApplication.shared.applicationState != .active {
            print("[PJSIPEngine] Push registration in background: unregister scheduled once idle")
            unregisterPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + pushIdleTimeout) { [weak self] in
                self?.runPendingUnregisterCheck()
            }
        }
    }

    @discardableResult
    func unregister() -> Bool {
        print("[PJSIPEngine] Unregistering...")

        guard isInitialized else {
            print("[PJSIPEngine] ❌ Engine not initialized")
            return false
        }

        // Appel en cours, ou appel annoncé par push dont l'INVITE n'est pas encore arrivé
        // (ex. l'utilisateur décroche sur CallKit, l'app passe au premier plan et Flutter
        // demande un unregister) : on reporte l'unregister, sinon le serveur n'enverrait
        // jamais l'INVITE et l'appel décroché ne s'établirait pas.
        let activeCalls = PJSIPGetActiveCallCount()
        let awaitingInvite = CallKitManager.shared.hasPendingPushCall()
        if activeCalls > 0 || awaitingInvite {
            print("[PJSIPEngine] Unregister deferred: \(activeCalls) call(s) in progress, awaitingInvite=\(awaitingInvite)")
            unregisterPending = true
            return true
        }
        unregisterPending = false
        print("[PJSIPEngine] Unregister allowed: no call, \(CallKitManager.shared.debugSummary())")

        // Flutter envoie plusieurs transitions (inactive, paused...) : un seul unregister suffit.
        guard isRegistered else {
            print("[PJSIPEngine] Already unregistered, skipping")
            return true
        }

        beginUnregisterBackgroundTask()
        let status = PJSIPUnregister()
        if status == 0 {
            print("[PJSIPEngine] ✓ Unregistration sent")
            isRegistered = false
            // La tâche d'arrière-plan sera terminée à la réponse du serveur (handleRegState).
            return true
        } else {
            print("[PJSIPEngine] ❌ PJSIPUnregister failed: \(status)")
            endUnregisterBackgroundTask()
            return false
        }
    }

    // MARK: - Native callbacks (main thread)

    private func handleRegState(statusCode: Int, registered: Bool) {
        print("[PJSIPEngine] Registration state: code=\(statusCode) registered=\(registered)")
        // Ne pas envoyer "200" pour un unregister réussi : Flutter le prendrait pour un enregistrement.
        let message: String
        if registered {
            message = "\(statusCode) OK"
        } else if (200..<300).contains(statusCode) {
            message = "0 Unregistered"
        } else {
            message = "\(statusCode) Registration failed"
        }
        lastRegistrationMessage = message
        VoipEventBridge.shared.emit(["type": "registration", "message": message])

        // Réponse du serveur reçue : l'unregister est terminé (ou a échoué), iOS peut suspendre l'app.
        if !registered && unregisterBgTask != .invalid {
            endUnregisterBackgroundTask()
        }

        // Enregistré : un appel annoncé par push doit recevoir son INVITE dans la foulée.
        if registered {
            CallKitManager.shared.sipRegistered()
        }

        // Rappel depuis le journal des appels / CarPlay en attente de l'enregistrement.
        if let pending = pendingSystemDial {
            if registered {
                pendingSystemDial = nil
                dialSystemCall(number: pending.number, uuid: pending.uuid)
            } else if statusCode >= 300 {
                print("[PJSIPEngine] System dial abandoned: registration failed (\(statusCode))")
                pendingSystemDial = nil
                CallKitManager.shared.outgoingCallFailed(uuid: pending.uuid)
            }
        }
    }

    private func handleIncomingCall(callId: Int, remoteInfo: String, sipCallId: String, pushCallId: String) {
        let caller = PJSIPEngine.parseCallerInfo(remoteInfo)
        let callerId = caller.display
        print("[PJSIPEngine] Incoming call \(callId) from \"\(callerId)\" (raw: \(remoteInfo), Call-ID: \(sipCallId), X-Push-Call-Id: \(pushCallId))")
        let call = CallInfo(callId: callId, caller: caller, isIncoming: true,
                            sipCallId: sipCallId, pushCallId: pushCallId)
        calls[callId] = call
        // Les numéros d'appel PJSIP sont réutilisés : repartir d'un état propre.
        locallyEndedCalls.remove(callId)

        let appActive = UIApplication.shared.applicationState == .active
        let managedByCallKit = CallKitManager.shared.handleIncomingSipCall(
            pjsipCallId: callId, callerId: callerId, callerNumber: caller.number,
            pushCallId: pushCallId, appActive: appActive)
        print("[PJSIPEngine] Incoming call \(callId) managedByCallKit=\(managedByCallKit)")

        // Comme sur Android, Flutter est toujours prévenu (écran d'appel entrant si l'app est ouverte).
        VoipEventBridge.shared.emit(
            ["type": "incoming_call", "callId": String(callId)].merging(call.callerFields) { a, _ in a })
    }

    private func handleCallState(callId: Int, state: Int32, lastStatus: Int, statusText: String) {
        switch state {
        case PJSIP_WRAPPER_CALL_RINGING:
            VoipEventBridge.shared.emit(["type": "call_ringing", "callId": String(callId)])

        case PJSIP_WRAPPER_CALL_CONNECTED:
            calls[callId]?.connected = true
            CallKitManager.shared.sipCallConnected(pjsipCallId: callId)
            var event: [String: Any] = ["type": "call_connected", "callId": String(callId)]
            if let call = calls[callId] {
                event.merge(call.callerFields) { a, _ in a }
            }
            VoipEventBridge.shared.emit(event)

        case PJSIP_WRAPPER_CALL_DISCONNECTED:
            let reason = "\(lastStatus) \(statusText)"
            // Appel entrant jamais décroché et non refusé par l'utilisateur (l'appelant a
            // raccroché, fin de sonnerie...) : notification d'appel manqué, comme sur Android.
            if let call = calls[callId], call.isIncoming, !call.connected,
               !locallyEndedCalls.contains(callId) {
                print("[PJSIPEngine] Incoming call \(callId) missed (\(reason))")
                MissedCallNotifier.shared.show(callerId: call.caller.display)
            }
            locallyEndedCalls.remove(callId)
            CallKitManager.shared.sipCallEnded(pjsipCallId: callId, lastStatus: lastStatus)
            calls.removeValue(forKey: callId)
            VoipEventBridge.shared.emit([
                "type": "call_ended",
                "callId": String(callId),
                "reason": reason,
            ])
            handleCallEnded(callId: callId)

        default:
            break
        }
    }

    /// Renvoie à Flutter l'état courant quand il s'abonne aux évènements.
    func replayStateToFlutter() {
        if let message = lastRegistrationMessage {
            VoipEventBridge.shared.emit(["type": "registration", "message": message])
        }
        for call in calls.values where call.connected {
            VoipEventBridge.shared.emit(
                ["type": "call_connected", "callId": String(call.callId)].merging(call.callerFields) { a, _ in a })
        }
        // App ouverte par un appui sur la notification d'appel manqué.
        if MissedCallNotifier.shared.consumePendingNavigation() {
            VoipEventBridge.shared.emit(["type": "navigate_to_call_history"])
        }
    }

    private func handleCallEnded(callId: Int) {
        print("[PJSIPEngine] Call \(callId) ended (unregisterPending=\(unregisterPending))")
        schedulePendingUnregisterCheck()
    }

    /// Envoie immédiatement l'unregister reporté (fin d'appel, push sans INVITE).
    /// iOS suspend l'app dès que l'écran CallKit se ferme (constaté : ~170 ms après le
    /// CANCEL) : une tâche d'arrière-plan garde l'app active le temps d'envoyer
    /// l'unregister et de recevoir sa réponse (voir unregister()).
    private func schedulePendingUnregisterCheck() {
        guard unregisterPending else { return }
        beginUnregisterBackgroundTask()
        // Après le traitement en cours de la fin d'appel (PJSIP libère l'appel).
        DispatchQueue.main.async { [weak self] in
            self?.runPendingUnregisterCheck(retryIfCallNotReleased: true)
        }
    }

    /// Un appel annoncé par push ne recevra plus d'INVITE (délai dépassé, refus de CallKit) :
    /// on vérifie si un unregister reporté doit maintenant être envoyé.
    func pushCallSettled() {
        schedulePendingUnregisterCheck()
    }

    private func runPendingUnregisterCheck(retryIfCallNotReleased: Bool = false) {
        guard unregisterPending else {
            endUnregisterBackgroundTask()
            return
        }
        if UIApplication.shared.applicationState == .active {
            print("[PJSIPEngine] Pending unregister cancelled: app is active")
            unregisterPending = false
            endUnregisterBackgroundTask()
            return
        }
        if retryIfCallNotReleased && PJSIPGetActiveCallCount() > 0
            && !CallKitManager.shared.hasPendingPushCall() {
            // Juste après la fin d'appel, PJSIP peut encore compter l'appel terminé :
            // une seule nouvelle vérification (la tâche d'arrière-plan reste active).
            print("[PJSIPEngine] Pending unregister: call not released yet, retrying in \(callReleaseRetryDelay)s")
            DispatchQueue.main.asyncAfter(deadline: .now() + callReleaseRetryDelay) { [weak self] in
                self?.runPendingUnregisterCheck()
            }
            return
        }
        if PJSIPGetActiveCallCount() > 0 || CallKitManager.shared.hasPendingPushCall() {
            // Sera re-vérifié à la fin du prochain appel (ou à l'expiration du push).
            print("[PJSIPEngine] Pending unregister still deferred: call in progress or INVITE awaited")
            endUnregisterBackgroundTask()
            return
        }
        guard isRegistered else {
            print("[PJSIPEngine] Pending unregister: already unregistered")
            unregisterPending = false
            endUnregisterBackgroundTask()
            return
        }
        print("[PJSIPEngine] Sending pending unregister (app in background, no call)")
        // unregister() relance la tâche d'arrière-plan, terminée à la réponse du serveur.
        _ = unregister()
    }

    // MARK: - Background task

    private func beginUnregisterBackgroundTask() {
        endUnregisterBackgroundTask()
        let task = UIApplication.shared.beginBackgroundTask(withName: "SIPUnregister") { [weak self] in
            print("[PJSIPEngine] Unregister background task expired")
            self?.endUnregisterBackgroundTask()
        }
        unregisterBgTask = task
        print("[PJSIPEngine] Unregister background task started (\(task.rawValue))")
        // Garde-fou si le serveur ne répond jamais.
        DispatchQueue.main.asyncAfter(deadline: .now() + unregisterBgTimeout) { [weak self] in
            guard let self = self, self.unregisterBgTask == task else { return }
            print("[PJSIPEngine] Unregister background task timeout")
            self.endUnregisterBackgroundTask()
        }
    }

    private func endUnregisterBackgroundTask() {
        guard unregisterBgTask != .invalid else { return }
        print("[PJSIPEngine] Unregister background task ended (\(unregisterBgTask.rawValue))")
        UIApplication.shared.endBackgroundTask(unregisterBgTask)
        unregisterBgTask = .invalid
    }

    // MARK: - Call Management

    /// Appel sortant lancé depuis l'app (Flutter) : appel SIP, puis signalé à CallKit
    /// (affichage CarPlay / écran verrouillé, audio géré par iOS).
    func makeCall(to number: String) -> String {
        guard let callId = placeSipCall(to: number) else { return "-1" }
        CallKitManager.shared.reportOutgoingSipCall(pjsipCallId: callId, number: dialedUser(number))
        return String(callId)
    }

    /// Lance l'appel SIP ; retourne le numéro d'appel PJSIP, ou nil en cas d'échec.
    private func placeSipCall(to number: String) -> Int? {
        print("[PJSIPEngine] Making call to: \(number)")

        guard isInitialized else {
            print("[PJSIPEngine] ❌ Engine not initialized")
            return nil
        }

        let callId = PJSIPMakeCall(number)

        if callId >= 0 {
            print("[PJSIPEngine] ✓ Call initiated, call ID: \(callId)")
            let user = dialedUser(number)
            let caller = CallerParts(display: user, name: "", number: user)
            calls[Int(callId)] = CallInfo(callId: Int(callId), caller: caller, isIncoming: false)
            VoipEventBridge.shared.emit(["type": "outgoing_call", "callId": String(callId)])
            return Int(callId)
        } else {
            print("[PJSIPEngine] ❌ PJSIPMakeCall failed")
            return nil
        }
    }

    /// Flutter envoie "101@domaine" (ou "sip:101@domaine") : on ne garde que le numéro.
    private func dialedUser(_ number: String) -> String {
        let dialed = number.hasPrefix("sip:") ? String(number.dropFirst(4)) : number
        return dialed.split(separator: "@", maxSplits: 1).first.map(String.init) ?? dialed
    }

    // MARK: - Rappel lancé par iOS (journal des appels, CarPlay)

    /// Appel demandé par iOS (CXStartCallAction déjà accepté par CallKit). L'app peut être
    /// en arrière-plan et désenregistrée : on s'enregistre d'abord, puis on appelle.
    func placeSystemCall(number: String, uuid: UUID) {
        let provisioning = ProvisioningManagerStub.shared
        guard provisioning.getUsername() != nil, provisioning.getPassword() != nil,
              provisioning.getDomain() != nil else {
            print("[PJSIPEngine] System dial failed: missing provisioning data")
            CallKitManager.shared.outgoingCallFailed(uuid: uuid)
            return
        }
        if isRegistered && (lastRegistrationMessage?.hasPrefix("200") ?? false) {
            dialSystemCall(number: number, uuid: uuid)
            return
        }
        print("[PJSIPEngine] System dial to \(number): registering first")
        pendingSystemDial = (number, uuid)
        // Même enregistrement que pour un push : désenregistré automatiquement une fois
        // l'appel terminé si l'app reste en arrière-plan.
        registerForIncomingPush()
        DispatchQueue.main.asyncAfter(deadline: .now() + systemDialRegisterTimeout) { [weak self] in
            guard let self = self, self.pendingSystemDial?.uuid == uuid else { return }
            print("[PJSIPEngine] System dial abandoned: not registered after \(Int(self.systemDialRegisterTimeout))s")
            self.pendingSystemDial = nil
            CallKitManager.shared.outgoingCallFailed(uuid: uuid)
        }
    }

    /// Rappel annulé par l'utilisateur avant l'enregistrement SIP.
    func cancelSystemCall(uuid: UUID) {
        if pendingSystemDial?.uuid == uuid {
            print("[PJSIPEngine] System dial cancelled before registration")
            pendingSystemDial = nil
            schedulePendingUnregisterCheck()
        }
    }

    private func dialSystemCall(number: String, uuid: UUID) {
        let target: String
        if number.contains("@") {
            target = number
        } else {
            let domain = ProvisioningManagerStub.shared.getDomain() ?? ""
            target = domain.isEmpty ? number : "\(number)@\(domain)"
        }
        guard let callId = placeSipCall(to: target) else {
            CallKitManager.shared.outgoingCallFailed(uuid: uuid)
            schedulePendingUnregisterCheck()
            return
        }
        CallKitManager.shared.attachOutgoingSipCall(uuid: uuid, pjsipCallId: callId)
        // Flutter (s'il est lancé) ouvre son écran d'appel sortant.
        VoipEventBridge.shared.emit([
            "type": "system_outgoing_call",
            "callId": String(callId),
            "callerNumber": dialedUser(number),
        ])
    }

    func acceptCall(callId: String) -> Bool {
        guard let call_id = Int32(callId) else {
            print("[PJSIPEngine] ❌ Invalid call ID: \(callId)")
            return false
        }

        // Appel affiché par CallKit : la réponse doit passer par CallKit
        // (il active la session audio puis appelle answerSipCall).
        if CallKitManager.shared.requestAnswer(pjsipCallId: Int(call_id)) {
            print("[PJSIPEngine] Answer requested through CallKit for call \(call_id)")
            return true
        }
        return answerSipCall(Int(call_id))
    }

    /// Répond réellement à l'appel SIP (200 OK).
    @discardableResult
    func answerSipCall(_ callId: Int) -> Bool {
        print("[PJSIPEngine] Accepting call: \(callId)")
        let status = PJSIPAcceptCall(Int32(callId))
        if status == 0 {
            print("[PJSIPEngine] ✓ Call accepted")
            return true
        } else {
            print("[PJSIPEngine] ❌ PJSIPAcceptCall failed: \(status)")
            return false
        }
    }

    func hangupCall(callId: String) -> Bool {
        guard let call_id = Int32(callId) else {
            print("[PJSIPEngine] ❌ Invalid call ID: \(callId)")
            return false
        }

        if CallKitManager.shared.requestEnd(pjsipCallId: Int(call_id)) {
            print("[PJSIPEngine] End requested through CallKit for call \(call_id)")
            return true
        }
        return hangupSipCall(Int(call_id))
    }

    /// Raccroche réellement l'appel SIP (BYE, CANCEL ou 603 Decline selon l'état).
    @discardableResult
    func hangupSipCall(_ callId: Int) -> Bool {
        print("[PJSIPEngine] Hanging up call: \(callId)")
        locallyEndedCalls.insert(callId)
        let status = PJSIPHangupCall(Int32(callId))
        if status == 0 {
            print("[PJSIPEngine] ✓ Call hung up")
            return true
        } else {
            print("[PJSIPEngine] ❌ PJSIPHangupCall failed: \(status)")
            return false
        }
    }

    func sendDtmf(callId: String, digits: String) -> Bool {
        guard let call_id = Int32(callId) else {
            print("[PJSIPEngine] ❌ Invalid call ID: \(callId)")
            return false
        }

        print("[PJSIPEngine] Sending DTMF: \(digits)")

        let status = PJSIPSendDTMF(call_id, digits)

        if status == 0 {
            print("[PJSIPEngine] ✓ DTMF sent")
            return true
        } else {
            print("[PJSIPEngine] ❌ PJSIPSendDTMF failed: \(status)")
            return false
        }
    }

    func setMuted(_ muted: Bool) {
        guard isInitialized else { return }
        let status = PJSIPSetMicMuted(muted ? 1 : 0)
        print("[PJSIPEngine] Microphone muted=\(muted) status=\(status)")
    }

    // MARK: - Audio Management

    func refreshAudio() throws {
        print("[PJSIPEngine] Refreshing audio devices...")

        guard isInitialized else {
            print("[PJSIPEngine] ❌ Engine not initialized")
            throw NSError(domain: "PJSIPEngine", code: -1, userInfo: [NSLocalizedDescriptionKey: "Engine not initialized"])
        }

        let status = PJSIPRefreshAudio()

        guard status == 0 else {
            print("[PJSIPEngine] ❌ PJSIPRefreshAudio failed: \(status)")
            throw NSError(domain: "PJSIPEngine", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to refresh audio devices"])
        }

        print("[PJSIPEngine] ✓ Audio devices refreshed")
    }

    // MARK: - Helpers

    /// "\"Jean Dupont\" <sip:101@domaine>" -> display "Jean Dupont (101)", name "Jean Dupont", number "101"
    static func parseCallerInfo(_ info: String) -> CallerParts {
        let trimmed = info.trimmingCharacters(in: .whitespaces)
        var displayName = ""
        if let firstQuote = trimmed.firstIndex(of: "\""),
           let lastQuote = trimmed.lastIndex(of: "\""), firstQuote < lastQuote {
            displayName = String(trimmed[trimmed.index(after: firstQuote)..<lastQuote])
                .trimmingCharacters(in: .whitespaces)
        } else if let lt = trimmed.firstIndex(of: "<") {
            displayName = String(trimmed[..<lt]).trimmingCharacters(in: .whitespaces)
        }

        var number = ""
        if let schemeRange = trimmed.range(of: "sip:") ?? trimmed.range(of: "tel:") {
            let rest = trimmed[schemeRange.upperBound...]
            number = String(rest.prefix { $0 != "@" && $0 != ">" && $0 != ";" })
        }

        let display: String
        if !displayName.isEmpty && !number.isEmpty && displayName != number {
            display = "\(displayName) (\(number))"
        } else if !displayName.isEmpty {
            display = displayName
        } else if !number.isEmpty {
            display = number
        } else {
            display = trimmed
        }
        return CallerParts(display: display, name: displayName, number: number)
    }
}

// MARK: - CallKit

/// Affiche les appels entrants avec l'interface native d'iOS (obligatoire pour les push VoIP)
/// et fait le lien entre les appels CallKit (UUID) et les appels SIP (call_id PJSIP).
final class CallKitManager: NSObject, CXProviderDelegate {
    static let shared = CallKitManager()

    private let provider: CXProvider
    private let callController = CXCallController()

    /// Délai maximal entre le push et la réception de l'INVITE SIP.
    private let inviteTimeout: TimeInterval = 15
    /// Délai maximal entre l'enregistrement SIP réussi et l'INVITE (voir sipRegistered).
    private let inviteAfterRegisterTimeout: TimeInterval = 5
    /// Délai pendant lequel un push peut encore concerner un appel déjà reçu par INVITE.
    private let sipCallPushWindow: TimeInterval = 60

    private final class Entry {
        let uuid: UUID
        var pjsipCallId: Int?
        var callerId: String
        /// Numéro de l'appelant / de l'appelé : identifiant CallKit (rappel depuis le journal).
        var number: String
        /// Appel sortant (lancé depuis l'app ou depuis le journal des appels / CarPlay).
        let isOutgoing: Bool
        var connected = false
        /// L'utilisateur a décroché avant l'arrivée de l'INVITE.
        var pendingAnswer: CXAnswerCallAction?
        /// Fin demandée localement (CallKit le sait déjà, inutile de lui signaler).
        var endedLocally = false
        /// "callId" du push (vide si l'appel ne vient pas d'un push).
        let pushCallId: String
        /// Numéro de l'appelant annoncé par le push (chiffres seulement).
        let pushCallerNumber: String
        let createdAt = Date()

        init(uuid: UUID, pjsipCallId: Int?, callerId: String, number: String = "",
             isOutgoing: Bool = false,
             pushCallId: String = "", pushCallerNumber: String = "") {
            self.uuid = uuid
            self.pjsipCallId = pjsipCallId
            self.callerId = callerId
            self.number = number
            self.isOutgoing = isOutgoing
            self.pushCallId = pushCallId
            self.pushCallerNumber = pushCallerNumber
        }
    }
    private var entries: [UUID: Entry] = [:]

    private override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.generic, .phoneNumber]
        config.includesCallsInRecents = true
        // Logo CelyaVox sur l'écran d'appel natif : un appui ouvre l'app (transfert, etc.).
        // Image "template" (seule la transparence compte), dans Assets.xcassets.
        if let icon = UIImage(named: "CallKitIcon")?.pngData() {
            config.iconTemplateImageData = icon
        } else {
            print("[CallKit] CallKitIcon introuvable dans Assets.xcassets")
        }
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: nil) // main queue
    }

    // MARK: Push VoIP

    /// À appeler pour CHAQUE push VoIP reçu (sinon iOS tue l'app et coupe les push).
    func reportIncomingCallFromPush(pushCallId: String, callerId: String, completion: @escaping () -> Void) {
        let trimmedPushCallId = pushCallId.trimmingCharacters(in: .whitespaces)
        let pushCallerNumber = CallerNumbers.digits(callerId)

        // App encore enregistrée : l'INVITE de cet appel peut arriver AVANT le push, et
        // l'appel est alors déjà affiché par CallKit. On ne crée pas de second appel :
        // on signale à nouveau le même UUID. CallKit répond "UUID déjà connu", ce qui
        // suffit à respecter l'obligation de signaler chaque push VoIP.
        let now = Date()
        let shown = entries.values
            .filter { !$0.isOutgoing && $0.pjsipCallId != nil && now.timeIntervalSince($0.createdAt) <= sipCallPushWindow }
            .sorted { $0.createdAt < $1.createdAt }
        if let existing = bestMatch(shown, pushCallId: trimmedPushCallId, callerNumber: pushCallerNumber) {
            print("[CallKit] Push \(trimmedPushCallId) for call already shown \(existing.uuid) " +
                  "(SIP call \(existing.pjsipCallId ?? -1)), no second call")
            provider.reportNewIncomingCall(with: existing.uuid, update: makeUpdate(entry: existing)) { error in
                if let error = error {
                    print("[CallKit] Re-report of existing call: \(error.localizedDescription) (expected)")
                }
                completion()
            }
            return
        }

        let uuid = UUID()
        let entry = Entry(uuid: uuid, pjsipCallId: nil, callerId: callerId,
                          number: CallerNumbers.dialable(callerId),
                          pushCallId: trimmedPushCallId,
                          pushCallerNumber: pushCallerNumber)
        entries[uuid] = entry
        print("[CallKit] Reporting push call \(uuid) pushCallId=\(pushCallId) caller=\"\(callerId)\"")

        provider.reportNewIncomingCall(with: uuid, update: makeUpdate(entry: entry)) { [weak self] error in
            if let error = error {
                // Ex. "Ne pas déranger", appel bloqué, appel déjà en cours.
                print("[CallKit] reportNewIncomingCall failed: \(error.localizedDescription)")
                self?.entries.removeValue(forKey: uuid)
                PJSIPEngine.shared.pushCallSettled()
            } else {
                print("[CallKit] Push call \(uuid) reported to CallKit")
            }
            completion()
        }

        // INVITE jamais reçu (enregistrement impossible, réseau...) : on retire l'appel de l'écran.
        DispatchQueue.main.asyncAfter(deadline: .now() + inviteTimeout) { [weak self] in
            self?.expirePushCall(uuid, reason: .failed, why: "no SIP INVITE \(Int(self?.inviteTimeout ?? 0))s after push")
        }
    }

    /// Enregistrement SIP réussi. Le PBX envoie l'INVITE dès qu'il voit l'enregistrement
    /// (en quelques dizaines de ms) : sans INVITE peu après, l'appelant a raccroché pendant
    /// le réveil et le PBX n'enverra plus rien. On arrête alors la sonnerie CallKit sans
    /// attendre `inviteTimeout`.
    func sipRegistered() {
        let pending = entries.values.filter { !$0.isOutgoing && $0.pjsipCallId == nil }.map { $0.uuid }
        guard !pending.isEmpty else { return }
        print("[CallKit] SIP registered, \(pending.count) push call(s) awaiting INVITE")
        DispatchQueue.main.asyncAfter(deadline: .now() + inviteAfterRegisterTimeout) { [weak self] in
            guard let self = self else { return }
            for uuid in pending {
                self.expirePushCall(uuid, reason: .unanswered,
                                    why: "no SIP INVITE \(Int(self.inviteAfterRegisterTimeout))s after registration")
            }
        }
    }

    /// Termine un appel annoncé par push dont l'INVITE n'est jamais arrivé.
    private func expirePushCall(_ uuid: UUID, reason: CXCallEndedReason, why: String) {
        guard let entry = entries[uuid], entry.pjsipCallId == nil else { return }
        print("[CallKit] Push call \(uuid) ended: \(why)")
        entry.pendingAnswer?.fail()
        if !entry.endedLocally {
            provider.reportCall(with: uuid, endedAt: nil, reason: reason)
        }
        entries.removeValue(forKey: uuid)
        // Appel jamais arrivé (appelant qui raccroche avant, réseau...) : appel manqué,
        // sauf refus par l'utilisateur ou autre appel en cours (comme sur Android).
        if !entry.endedLocally && PJSIPGetActiveCallCount() == 0 {
            MissedCallNotifier.shared.show(callerId: entry.callerId)
        }
        PJSIPEngine.shared.pushCallSettled()
    }

    /// État des appels CallKit, pour le journal.
    func debugSummary() -> String {
        let now = Date()
        let items = entries.values.map {
            "\($0.uuid.uuidString.prefix(8)) sip=\($0.pjsipCallId.map(String.init) ?? "none") " +
            "age=\(Int(now.timeIntervalSince($0.createdAt)))s answered=\($0.pendingAnswer != nil)"
        }
        return "callKitEntries=\(entries.count) [\(items.joined(separator: "; "))]"
    }

    /// Un appel annoncé par push attend encore son INVITE SIP.
    func hasPendingPushCall() -> Bool {
        let now = Date()
        return entries.values.contains {
            !$0.isOutgoing && $0.pjsipCallId == nil && now.timeIntervalSince($0.createdAt) <= inviteTimeout
        }
    }

    // MARK: SIP -> CallKit

    /// Retourne true si l'appel est (ou sera) géré par CallKit.
    func handleIncomingSipCall(pjsipCallId: Int, callerId: String, callerNumber: String,
                               pushCallId: String, appActive: Bool) -> Bool {
        // INVITE attendu suite à un push : on l'associe à l'appel CallKit déjà affiché.
        if let entry = matchPendingPush(pushCallId: pushCallId, callerNumber: callerNumber) {
            entry.pjsipCallId = pjsipCallId
            let inviteNumber = CallerNumbers.dialable(callerNumber)
            if !callerId.isEmpty || !inviteNumber.isEmpty {
                if !callerId.isEmpty { entry.callerId = callerId }
                if !inviteNumber.isEmpty { entry.number = inviteNumber }
                provider.reportCall(with: entry.uuid, updated: makeUpdate(entry: entry))
            }
            print("[CallKit] SIP call \(pjsipCallId) matched push call \(entry.uuid)")
            if entry.endedLocally {
                PJSIPEngine.shared.hangupSipCall(pjsipCallId)
            } else if let action = entry.pendingAnswer {
                entry.pendingAnswer = nil
                answer(entry: entry, action: action)
            }
            return true
        }

        // App ouverte, sans push : l'écran Flutter suffit (comme sur Android).
        if appActive { return false }

        // App en arrière-plan mais encore enregistrée (ex. appel juste terminé) : CallKit.
        // L'en-tête X-Push-Call-Id et le numéro sont gardés pour reconnaître le push
        // de ce même appel s'il arrive après l'INVITE (voir reportIncomingCallFromPush).
        let uuid = UUID()
        let entry = Entry(uuid: uuid, pjsipCallId: pjsipCallId, callerId: callerId,
                          number: CallerNumbers.dialable(callerNumber),
                          pushCallId: pushCallId.trimmingCharacters(in: .whitespaces),
                          pushCallerNumber: CallerNumbers.digits(callerNumber))
        entries[uuid] = entry
        provider.reportNewIncomingCall(with: uuid, update: makeUpdate(entry: entry)) { [weak self] error in
            if let error = error {
                print("[CallKit] reportNewIncomingCall failed: \(error.localizedDescription)")
                self?.entries.removeValue(forKey: uuid)
                PJSIPEngine.shared.hangupSipCall(pjsipCallId)
            }
        }
        return true
    }

    func sipCallConnected(pjsipCallId: Int) {
        guard let entry = entry(forSip: pjsipCallId) else { return }
        entry.connected = true
        if entry.isOutgoing {
            provider.reportOutgoingCall(with: entry.uuid, connectedAt: nil)
        }
    }

    func sipCallEnded(pjsipCallId: Int, lastStatus: Int) {
        guard let entry = entry(forSip: pjsipCallId) else { return }
        entries.removeValue(forKey: entry.uuid)
        entry.pendingAnswer?.fail()
        if entry.endedLocally { return }
        let reason: CXCallEndedReason
        if entry.connected {
            reason = .remoteEnded
        } else if entry.isOutgoing {
            // Occupé, refusé, pas de réponse : "sans réponse" ; le reste : échec.
            reason = [408, 480, 486, 487, 600, 603].contains(lastStatus) ? .unanswered : .failed
        } else if lastStatus == 487 {
            reason = .unanswered          // appelant a raccroché avant la réponse
        } else {
            reason = .failed
        }
        print("[CallKit] SIP call \(pjsipCallId) ended (status=\(lastStatus)) -> \(reason.rawValue)")
        provider.reportCall(with: entry.uuid, endedAt: nil, reason: reason)
    }

    /// Parmi des appels candidats (triés du plus ancien au plus récent) :
    /// 1. celui dont l'identifiant de push est égal à `pushCallId` (si connu) ;
    /// 2. sinon, le premier de même numéro d'appelant (accepté si l'un des numéros est inconnu).
    /// Un identifiant différent n'empêche pas l'association par numéro : l'app ne gère
    /// qu'un appel à la fois, et un second appel CallKit pour la même sonnerie serait pire.
    private func bestMatch(_ candidates: [Entry], pushCallId: String, callerNumber: String) -> Entry? {
        if !pushCallId.isEmpty, let byId = candidates.first(where: { $0.pushCallId == pushCallId }) {
            return byId
        }
        return candidates.first {
            CallerNumbers.match($0.pushCallerNumber, callerNumber, acceptIfUnknown: true)
        }
    }

    /// Push en attente correspondant à cet INVITE :
    /// 1. X-Push-Call-Id de l'INVITE == "callId" du push (si les deux sont connus) ;
    /// 2. sinon, même numéro d'appelant (accepté si l'un des numéros est inconnu).
    /// Seuls les push reçus depuis moins de `inviteTimeout` sont candidats ; le plus ancien gagne.
    private func matchPendingPush(pushCallId: String, callerNumber: String) -> Entry? {
        let now = Date()
        let headerId = pushCallId.trimmingCharacters(in: .whitespaces)
        let pending = entries.values
            .filter { !$0.isOutgoing && $0.pjsipCallId == nil && now.timeIntervalSince($0.createdAt) <= inviteTimeout }
            .sorted { $0.createdAt < $1.createdAt }

        let match = bestMatch(pending, pushCallId: headerId, callerNumber: callerNumber)
        print("[CallKit] matchPendingPush header=\(headerId) number=\(callerNumber) " +
              "pending=\(pending.count) -> \(match?.uuid.uuidString ?? "none")")
        return match
    }

    // MARK: Appels sortants

    /// Appel sortant lancé depuis l'app, déjà parti en SIP : signalé à CallKit pour
    /// l'affichage (CarPlay, écran verrouillé) et la gestion audio par iOS.
    /// Si CallKit refuse, l'appel continue sans CallKit (comme avant).
    func reportOutgoingSipCall(pjsipCallId: Int, number: String) {
        let uuid = UUID()
        let entry = Entry(uuid: uuid, pjsipCallId: pjsipCallId, callerId: number,
                          number: CallerNumbers.dialable(number), isOutgoing: true)
        entries[uuid] = entry
        let action = CXStartCallAction(call: uuid, handle: makeHandle(entry: entry))
        callController.request(CXTransaction(action: action)) { [weak self] error in
            if let error = error {
                print("[CallKit] Outgoing call \(pjsipCallId) not shown by CallKit: \(error.localizedDescription)")
                DispatchQueue.main.async { self?.entries.removeValue(forKey: uuid) }
            } else {
                print("[CallKit] Outgoing call \(pjsipCallId) reported to CallKit as \(uuid)")
            }
        }
    }

    /// Rappel demandé par iOS (journal des appels, CarPlay) via une NSUserActivity
    /// INStartCallIntent. Retourne true si l'activité a été prise en charge.
    func handleStartCallActivity(_ userActivity: NSUserActivity) -> Bool {
        guard let intent = userActivity.interaction?.intent as? INStartCallIntent else { return false }
        let raw = intent.contacts?.first?.personHandle?.value ?? ""
        // Anciens appels enregistrés sous un nom ("Jean (101)") : on retrouve le numéro.
        let number = CallerNumbers.dialable(raw)
        guard !number.isEmpty else {
            print("[CallKit] INStartCallIntent without dialable number (\(raw)), ignored")
            return true
        }
        print("[CallKit] Call requested by iOS (recents / CarPlay) to \(number)")
        startSystemCall(number: number)
        return true
    }

    /// Appel sortant demandé par iOS : affiché par CallKit tout de suite, l'appel SIP part
    /// dans provider(_:perform: CXStartCallAction) une fois l'app enregistrée.
    private func startSystemCall(number: String) {
        // Même demande reçue deux fois (scène et app) : un seul appel.
        let now = Date()
        if entries.values.contains(where: {
            $0.isOutgoing && $0.number == number && now.timeIntervalSince($0.createdAt) < 3
        }) {
            print("[CallKit] System call to \(number) already in progress, duplicate request ignored")
            return
        }
        let uuid = UUID()
        let entry = Entry(uuid: uuid, pjsipCallId: nil, callerId: number,
                          number: number, isOutgoing: true)
        entries[uuid] = entry
        let action = CXStartCallAction(call: uuid, handle: makeHandle(entry: entry))
        callController.request(CXTransaction(action: action)) { [weak self] error in
            if let error = error {
                print("[CallKit] System call to \(number) refused by CallKit: \(error.localizedDescription)")
                DispatchQueue.main.async { self?.entries.removeValue(forKey: uuid) }
            }
        }
    }

    /// L'appel SIP d'un rappel demandé par iOS est parti.
    func attachOutgoingSipCall(uuid: UUID, pjsipCallId: Int) {
        guard let entry = entries[uuid], !entry.endedLocally else {
            print("[CallKit] System call \(uuid) already ended, hanging up SIP call \(pjsipCallId)")
            PJSIPEngine.shared.hangupSipCall(pjsipCallId)
            return
        }
        entry.pjsipCallId = pjsipCallId
    }

    /// Le rappel demandé par iOS n'a pas pu partir (pas d'enregistrement, échec SIP).
    func outgoingCallFailed(uuid: UUID) {
        guard let entry = entries.removeValue(forKey: uuid) else { return }
        if !entry.endedLocally {
            provider.reportCall(with: uuid, endedAt: nil, reason: .failed)
        }
    }

    // MARK: Flutter -> CallKit

    /// Si l'appel est géré par CallKit, demande la réponse via CallKit et retourne true.
    func requestAnswer(pjsipCallId: Int) -> Bool {
        guard let entry = entry(forSip: pjsipCallId) else { return false }
        request(CXAnswerCallAction(call: entry.uuid)) {
            PJSIPEngine.shared.answerSipCall(pjsipCallId)
        }
        return true
    }

    /// Si l'appel est géré par CallKit, demande la fin via CallKit et retourne true.
    func requestEnd(pjsipCallId: Int) -> Bool {
        guard let entry = entry(forSip: pjsipCallId) else { return false }
        request(CXEndCallAction(call: entry.uuid)) {
            PJSIPEngine.shared.hangupSipCall(pjsipCallId)
        }
        return true
    }

    private func request(_ action: CXCallAction, fallback: @escaping () -> Void) {
        callController.request(CXTransaction(action: action)) { error in
            if let error = error {
                print("[CallKit] Transaction failed: \(error.localizedDescription), falling back to PJSIP")
                DispatchQueue.main.async(execute: fallback)
            }
        }
    }

    // MARK: CXProviderDelegate

    func providerDidReset(_ provider: CXProvider) {
        print("[CallKit] Provider reset")
        for entry in entries.values {
            if let pjsipCallId = entry.pjsipCallId { PJSIPEngine.shared.hangupSipCall(pjsipCallId) }
        }
        entries.removeAll()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        print("[CallKit] Answer action for \(action.callUUID), known=\(entries[action.callUUID] != nil), " +
              "sipCall=\(entries[action.callUUID]?.pjsipCallId.map(String.init) ?? "none")")
        guard let entry = entries[action.callUUID] else { action.fail(); return }
        if entry.pjsipCallId == nil {
            // INVITE pas encore reçu : on répondra dès son arrivée.
            print("[CallKit] Answer before INVITE, waiting for SIP call")
            entry.pendingAnswer = action
            return
        }
        answer(entry: entry, action: action)
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        print("[CallKit] End action for \(action.callUUID), known=\(entries[action.callUUID] != nil)")
        guard let entry = entries[action.callUUID] else { action.fulfill(); return }
        entry.endedLocally = true
        entry.pendingAnswer?.fail()
        entry.pendingAnswer = nil
        if let pjsipCallId = entry.pjsipCallId {
            PJSIPEngine.shared.hangupSipCall(pjsipCallId)
        } else if entry.isOutgoing {
            // Rappel annulé avant le départ de l'appel SIP.
            entries.removeValue(forKey: entry.uuid)
            PJSIPEngine.shared.cancelSystemCall(uuid: entry.uuid)
        } else {
            // Refusé avant l'INVITE : il sera rejeté à son arrivée (handleIncomingSipCall).
            print("[CallKit] Declined before INVITE")
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        guard let entry = entries[action.callUUID] else { action.fail(); return }
        print("[CallKit] Start call action for \(action.callUUID), sipCall=\(entry.pjsipCallId.map(String.init) ?? "none")")
        configureAudioSession()
        action.fulfill()
        provider.reportOutgoingCall(with: entry.uuid, startedConnectingAt: nil)
        if entry.pjsipCallId == nil {
            // Rappel demandé par iOS : l'appel SIP part maintenant (après enregistrement).
            PJSIPEngine.shared.placeSystemCall(number: entry.number, uuid: entry.uuid)
        }
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        PJSIPEngine.shared.setMuted(action.isMuted)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        guard let entry = entries[action.callUUID], let pjsipCallId = entry.pjsipCallId else { action.fail(); return }
        _ = PJSIPEngine.shared.sendDtmf(callId: String(pjsipCallId), digits: action.digits)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        action.fail() // mise en attente non supportée
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        // CallKit a activé la session audio : PJSIP peut ouvrir le micro / haut-parleur.
        // Le périphérique a pu être ouvert à la réponse (200 OK), avant cette activation,
        // et resterait muet : on le rouvre dans la session désormais active.
        let status = PJSIPRestartAudio()
        print("[CallKit] Audio session activated, audio device restart status=\(status)")
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        print("[CallKit] Audio session deactivated")
        _ = PJSIPSetNoSoundDevice()
    }

    // MARK: Helpers

    private func answer(entry: Entry, action: CXAnswerCallAction) {
        guard let pjsipCallId = entry.pjsipCallId else { action.fail(); return }
        configureAudioSession()
        if PJSIPEngine.shared.answerSipCall(pjsipCallId) {
            action.fulfill()
        } else {
            action.fail()
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
        } catch {
            print("[CallKit] Audio session configuration failed: \(error.localizedDescription)")
        }
    }

    private func entry(forSip pjsipCallId: Int) -> Entry? {
        return entries.values.first { $0.pjsipCallId == pjsipCallId }
    }

    /// Identifiant CallKit : le numéro (type "numéro de téléphone", pour rappeler depuis
    /// le journal des appels et CarPlay), sinon le texte affiché.
    private func makeHandle(entry: Entry) -> CXHandle {
        if !entry.number.isEmpty {
            return CXHandle(type: .phoneNumber, value: entry.number)
        }
        let display = entry.callerId.isEmpty ? "Appel entrant" : entry.callerId
        return CXHandle(type: .generic, value: display)
    }

    private func makeUpdate(entry: Entry) -> CXCallUpdate {
        let update = CXCallUpdate()
        let display = entry.callerId.isEmpty ? (entry.number.isEmpty ? "Appel entrant" : entry.number) : entry.callerId
        update.remoteHandle = makeHandle(entry: entry)
        update.localizedCallerName = display
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = true
        return update
    }
}

// MARK: - Caller numbers

/// Comparaison des numéros d'appelant entre le push et l'INVITE (même règle qu'Android).
enum CallerNumbers {
    /// Garde uniquement les chiffres : "Jean (+33 6 12 34 56 78)" -> "33612345678".
    static func digits(_ value: String) -> String {
        return value.filter { $0.isASCII && $0.isNumber }
    }

    /// Même numéro ? Égalité stricte, ou mêmes 9 derniers chiffres pour les numéros
    /// longs (+33 6… et 06… désignent le même numéro).
    static func match(_ a: String, _ b: String, acceptIfUnknown: Bool) -> Bool {
        let da = digits(a)
        let db = digits(b)
        if da.isEmpty || db.isEmpty { return acceptIfUnknown }
        if da == db { return true }
        return da.count >= 9 && db.count >= 9 && da.suffix(9) == db.suffix(9)
    }

    /// Numéro composable, ou "" : "+33 6 12 34 56 78" -> "+33612345678", "101" -> "101",
    /// "Jean (101)" -> "101", "anonymous" -> "".
    static func dialable(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if let open = trimmed.lastIndex(of: "("), let close = trimmed.lastIndex(of: ")"), open < close {
            let inner = dialable(String(trimmed[trimmed.index(after: open)..<close]))
            if !inner.isEmpty { return inner }
        }
        let allowed = Set("+0123456789 .-")
        guard !trimmed.isEmpty, trimmed.allSatisfy({ allowed.contains($0) }) else { return "" }
        let cleaned = trimmed.filter { $0 == "+" || ($0.isASCII && $0.isNumber) }
        return digits(cleaned).isEmpty ? "" : cleaned
    }
}

// MARK: - Call Quality Store
/// Résumés de qualité des 10 derniers appels (écran « État de l'application »).
/// Stockés uniquement sur le téléphone (UserDefaults), jamais envoyés au serveur.
enum CallQualityStore {
    private static let key = "celyavox_call_quality_history"
    private static let maxCalls = 10
    /// En dessous, RTCP n'a pas le temps de produire des statistiques fiables.
    private static let minDurationSec = 10

    /// json : objet produit par wrapper_on_stream_destroyed (PJSIPWrapper.mm).
    static func add(json: String) {
        guard let data = json.data(using: .utf8),
              var entry = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            print("[CallQualityStore] Invalid quality JSON: \(json)")
            return
        }
        let duration = (entry["durationSec"] as? NSNumber)?.intValue ?? 0
        guard duration >= minDurationSec else {
            print("[CallQualityStore] Call too short for quality stats; ignored")
            return
        }
        entry["endedAt"] = Int(Date().timeIntervalSince1970 * 1000)
        guard let out = try? JSONSerialization.data(withJSONObject: entry),
              let line = String(data: out, encoding: .utf8) else { return }
        var history = UserDefaults.standard.stringArray(forKey: key) ?? []
        history.insert(line, at: 0)
        UserDefaults.standard.set(Array(history.prefix(maxCalls)), forKey: key)
    }

    /// Du plus récent au plus ancien, en JSON (lu par Flutter).
    static func list() -> [String] {
        return UserDefaults.standard.stringArray(forKey: key) ?? []
    }
}
