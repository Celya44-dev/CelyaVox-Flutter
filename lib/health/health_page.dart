import 'package:flutter/material.dart';

import '../log/app_logger.dart';
import '../support/report_mailer.dart';
import '../ui/widgets/celya_widgets.dart';
import 'call_quality.dart';
import 'health_model.dart';
import 'health_rules.dart';
import 'health_service.dart';
import 'network_test.dart';

/// Écran « État de l'application », destiné au support.
class HealthPage extends StatefulWidget {
  const HealthPage({super.key});

  @override
  State<HealthPage> createState() => _HealthPageState();
}

class _HealthPageState extends State<HealthPage> with WidgetsBindingObserver {
  HealthSnapshot? _snapshot;
  Object? _error;
  bool _loading = false;
  bool _exporting = false;
  NetworkTestResult? _networkTest;
  bool _testing = false;
  List<CallQuality> _calls = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Retour d'un écran de réglages : un réglage a peut-être changé.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final snap = await HealthService.instance.snapshot();
      var calls = _calls;
      try {
        calls = await HealthService.instance.callQualityHistory();
      } catch (e) {
        await AppLogger.instance.log('Call quality history error: $e');
      }
      if (!mounted) return;
      setState(() {
        _snapshot = snap;
        _calls = calls;
        _error = null;
      });
    } catch (e) {
      await AppLogger.instance.log('Health snapshot error: $e');
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _runAction(String action) async {
    try {
      await HealthService.instance.runAction(action);
      if (action == 'resend_token') await _refresh();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Action impossible : $e')),
      );
    }
  }

  Future<void> _runNetworkTest() async {
    if (_testing) return;
    setState(() => _testing = true);
    try {
      final result = await HealthService.instance.runNetworkTest();
      if (mounted) setState(() => _networkTest = result);
      // Le REGISTER du test met aussi à jour « Dernier enregistrement SIP ».
      await _refresh();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Test réseau impossible : $e')),
      );
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _showCall(CallQuality call) {
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Appel ${call.incoming ? 'entrant' : 'sortant'} · '
            '${HealthRules.formatDate(call.endedAt)}'),
        content: SelectableText([
          'Durée : ${call.durationSec} s',
          'Codec : ${call.codec.isEmpty ? '–' : call.codec}',
          'Réseau : ${call.network ?? 'inconnu'}',
          'Paquets reçus : ${call.rxPkt} (perdus : ${call.rxLoss})',
          'Paquets émis : ${call.txPkt} (perdus selon le correspondant : ${call.txLoss})',
          '',
          ...call.describe().split(' · '),
        ].join('\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Fermer'),
          ),
        ],
      ),
    );
  }

  /// Même fonctionnement que « Envoyer les logs » : fichiers envoyés par mail
  /// à l'adresse de support fixée au build.
  Future<void> _export() async {
    final snap = _snapshot;
    if (snap == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      await AppLogger.instance.log('User requested health report export');
      final report = await HealthService.instance.writeReport(
        snap,
        networkTest: _networkTest,
        calls: _calls,
      );
      final paths = <String>[report.path];
      try {
        final logs = await AppLogger.instance.getLogFile();
        if (await logs.exists()) paths.add(logs.path);
      } catch (_) {
        // Rapport seul si les logs sont indisponibles.
      }
      final nativeLogs = await HealthService.instance.nativeLogFile();
      if (nativeLogs != null) paths.add(nativeLogs);
      if (!mounted) return;
      await ReportMailer.send(
        subject: 'CelyaVox - État de l\'application',
        body: 'Rapport d\'état CelyaVox et logs en pièces jointes.',
        attachmentPaths: paths,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur export : $e')),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;
    return Scaffold(
      appBar: CelyaAppBar(
        title: const Text('État de l\'application'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: snap == null
          ? Center(
              child: _error != null
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text('Impossible de lire l\'état : $_error',
                          textAlign: TextAlign.center),
                    )
                  : const CircularProgressIndicator(),
            )
          // Bord à bord : le bas de la liste ne passe pas sous la barre de navigation.
          : SafeArea(
              top: false,
              child: RefreshIndicator(
                onRefresh: _refresh,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _GlobalCard(snapshot: snap),
                    for (final section in HealthSection.values)
                      if (snap.inSection(section).isNotEmpty) ...[
                        SectionHeader(section.title),
                        Card(
                          child: Column(
                            children: [
                              for (final (i, check)
                                  in snap.inSection(section).indexed) ...[
                                if (i > 0)
                                  const Divider(
                                      height: 1, indent: 16, endIndent: 16),
                                _CheckTile(check: check, onAction: _runAction),
                              ],
                            ],
                          ),
                        ),
                      ],
                    const SectionHeader('Test réseau'),
                    _NetworkTestCard(
                      result: _networkTest,
                      testing: _testing,
                      onRun: _runNetworkTest,
                    ),
                    const SectionHeader('Qualité des derniers appels'),
                    _CallQualityCard(calls: _calls, onTap: _showCall),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _exporting ? null : _export,
                      icon: _exporting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.share),
                      label: const Text('Envoyer le rapport'),
                    ),
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ),
    );
  }
}

Color _statusColor(BuildContext context, HealthStatus status) =>
    switch (status) {
      HealthStatus.ok => Colors.green.shade600,
      HealthStatus.warning => Colors.orange.shade700,
      HealthStatus.critical => Theme.of(context).colorScheme.error,
      HealthStatus.notApplicable => Colors.grey,
    };

IconData _statusIcon(HealthStatus status) => switch (status) {
      HealthStatus.ok => Icons.check_circle,
      HealthStatus.warning => Icons.warning_amber_rounded,
      HealthStatus.critical => Icons.error,
      HealthStatus.notApplicable => Icons.remove_circle_outline,
    };

class _GlobalCard extends StatelessWidget {
  const _GlobalCard({required this.snapshot});

  final HealthSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final status = snapshot.globalStatus;
    final color = _statusColor(context, status);
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(_statusIcon(status), color: color, size: 40),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(status.label,
                      style:
                          theme.textTheme.titleLarge?.copyWith(color: color)),
                  const SizedBox(height: 4),
                  Text(
                      'Mis à jour le ${HealthRules.formatDate(snapshot.generatedAt)}',
                      style: theme.textTheme.bodySmall),
                  Text(snapshot.device.summary,
                      style: theme.textTheme.bodySmall),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CheckTile extends StatelessWidget {
  const _CheckTile({required this.check, required this.onAction});

  final HealthCheck check;
  final ValueChanged<String> onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final action = check.action;
    return ListTile(
      leading: Icon(_statusIcon(check.status),
          color: _statusColor(context, check.status)),
      title: Text(check.title),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(check.rawValue,
              style:
                  theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace')),
          if (check.message != null) Text(check.message!),
        ],
      ),
      trailing: action == null
          ? null
          : TextButton(
              onPressed: () => onAction(action),
              child: Text(action == 'resend_token' ? 'Renvoyer' : 'Ouvrir'),
            ),
    );
  }
}

class _NetworkTestCard extends StatelessWidget {
  const _NetworkTestCard(
      {required this.result, required this.testing, required this.onRun});

  final NetworkTestResult? result;
  final bool testing;
  final VoidCallback onRun;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = result;
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (r == null)
            const ListTile(
              title: Text('Non lancé'),
              subtitle: Text(
                  'Mesure le DNS du domaine SIP et l\'aller-retour d\'un REGISTER. '
                  'Au-delà de 3 s au total, un appel reçu par push peut être manqué.'),
            )
          else if (r.refusal != null)
            ListTile(
              leading: Icon(_statusIcon(HealthStatus.warning),
                  color: _statusColor(context, HealthStatus.warning)),
              title: Text(r.refusal!),
            )
          else
            for (final step in r.steps)
              ListTile(
                dense: true,
                leading: Icon(_statusIcon(step.status),
                    color: _statusColor(context, step.status)),
                title: Text(step.durationMs == null
                    ? step.name
                    : '${step.name} · ${step.durationMs} ms'),
                subtitle: SelectableText(step.detail,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(fontFamily: 'monospace')),
              ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: OutlinedButton.icon(
              onPressed: testing ? null : onRun,
              icon: testing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.network_check),
              label: Text(testing ? 'Test en cours…' : 'Tester le réseau'),
            ),
          ),
        ],
      ),
    );
  }
}

class _CallQualityCard extends StatelessWidget {
  const _CallQualityCard({required this.calls, required this.onTap});

  final List<CallQuality> calls;
  final ValueChanged<CallQuality> onTap;

  @override
  Widget build(BuildContext context) {
    if (calls.isEmpty) {
      return const Card(
        child: ListTile(
          title: Text('Aucun appel mesuré'),
          subtitle: Text(
              'Les appels de plus de 10 secondes apparaîtront ici (10 au maximum).'),
        ),
      );
    }
    return Card(
      child: Column(
        children: [
          for (final (i, call) in calls.indexed) ...[
            if (i > 0) const Divider(height: 1, indent: 16, endIndent: 16),
            ListTile(
              leading: Icon(_statusIcon(call.status),
                  color: _statusColor(context, call.status)),
              title: Text('${HealthRules.formatDate(call.endedAt)} · '
                  '${call.incoming ? 'entrant' : 'sortant'} · ${call.durationSec} s'),
              subtitle: Text(
                  '${call.worstMeasure} · ${call.codec.isEmpty ? '–' : call.codec}'
                  '${call.network == null ? '' : ' · ${call.network}'}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => onTap(call),
            ),
          ],
        ],
      ),
    );
  }
}
