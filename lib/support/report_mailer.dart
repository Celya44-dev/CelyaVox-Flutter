import 'package:flutter_email_sender/flutter_email_sender.dart';

/// Adresse de destination des rapports, fixée au build :
///   flutter build ... --dart-define=SUPPORT_EMAIL=support@example.com
/// (dans la CI : variable GitHub `SUPPORT_EMAIL`).
const String kSupportEmail = String.fromEnvironment('SUPPORT_EMAIL');

/// Envoie des fichiers de diagnostic par mail via le client mail natif
/// (pas de feuille de partage générique).
class ReportMailer {
  ReportMailer._();

  static bool get isConfigured => kSupportEmail.trim().isNotEmpty;

  /// Ouvre le composeur mail pré-rempli avec le destinataire fixé au build.
  /// Lève une [StateError] si l'adresse n'est pas configurée ou si aucun
  /// client mail n'est disponible sur l'appareil.
  static Future<void> send({
    required String subject,
    required String body,
    required List<String> attachmentPaths,
  }) async {
    if (!isConfigured) {
      throw StateError(
        'Adresse de support non configurée dans ce build (SUPPORT_EMAIL).',
      );
    }
    final email = Email(
      recipients: [kSupportEmail.trim()],
      subject: subject,
      body: body,
      attachmentPaths: attachmentPaths,
      isHTML: false,
    );
    try {
      await FlutterEmailSender.send(email);
    } catch (e) {
      throw StateError(
        'Impossible d\'ouvrir le client mail. '
        'Vérifiez qu\'un compte mail est configuré sur l\'appareil. ($e)',
      );
    }
  }
}
