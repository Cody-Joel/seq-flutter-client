import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

const String kDefaultSeqdUrl = String.fromEnvironment(
  'SEQD_URL',
  defaultValue: 'http://127.0.0.1:8810',
);

void main() {
  runApp(const SeqStationApp());
}

class SeqStationApp extends StatefulWidget {
  const SeqStationApp({super.key});

  @override
  State<SeqStationApp> createState() => _SeqStationAppState();
}

class _SeqStationAppState extends State<SeqStationApp> {
  ThemeMode _themeMode = ThemeMode.dark;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SEQ Station',
      themeMode: _themeMode,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF00A88F),
          brightness: Brightness.light,
        ),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF00A88F),
          brightness: Brightness.dark,
        ),
      ),
      home: SeqDashboardPage(
        themeMode: _themeMode,
        onToggleTheme: () {
          setState(() {
            _themeMode =
                _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
          });
        },
      ),
    );
  }
}

class SeqDashboardPage extends StatefulWidget {
  const SeqDashboardPage({
    super.key,
    required this.themeMode,
    required this.onToggleTheme,
  });

  final ThemeMode themeMode;
  final VoidCallback onToggleTheme;

  @override
  State<SeqDashboardPage> createState() => _SeqDashboardPageState();
}

class _SeqDashboardPageState extends State<SeqDashboardPage> {
  final http.Client _client = http.Client();
  final TextEditingController _urlController =
      TextEditingController(text: kDefaultSeqdUrl);

  int _tabIndex = 0;
  bool _loading = false;
  bool _online = false;
  String? _telemetryRaw;
  String? _errorText;
  Map<String, dynamic> _report = {};
  List<dynamic> _jobs = [];

  double _freq = 0.20;
  double _recency = 0.15;
  double _gap = 0.45;
  double _pair = 0.20;
  final List> _experimentLog = [];

  @override
  void initState() {
    super.initState();
    refreshAll();
  }

  @override
  void dispose() {
    _client.close();
    _urlController.dispose();
    super.dispose();
  }

  String get _baseUrl {
    final raw = _urlController.text.trim();
    if (raw.isEmpty) return kDefaultSeqdUrl;
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  bool get _isDegraded {
    if (!_online || _errorText != null) return true;
    final t = (_telemetryRaw ?? '').toLowerCase();
    return t.contains('stale') || t.contains('degraded') || t.contains('err');
  }

  Future<void> refreshAll() async {
    setState(() {
      _loading = true;
      _errorText = null;
    });
    try {
      final reportResp = await _client
          .get(Uri.parse('$_baseUrl/report'))
          .timeout(const Duration(seconds: 4));

      String? telem;
      reportResp.headers.forEach((k, v) {
        if (k.toLowerCase() == 'x-seqd-telemetry') {
          telem = v;
        }
      });

      Map<String, dynamic> parsedReport = {};
      if (reportResp.statusCode == 200) {
        final decoded = jsonDecode(reportResp.body);
        if (decoded is Map<String, dynamic>) {
          parsedReport = decoded;
        }
      } else {
        throw Exception('GET /report -> HTTP ${reportResp.statusCode}');
      }

      List<dynamic> parsedJobs = [];
      try {
        final jobsResp = await _client
            .get(Uri.parse('$_baseUrl/jobs'))
            .timeout(const Duration(seconds: 4));
        if (jobsResp.statusCode == 200) {
          final decodedJobs = jsonDecode(jobsResp.body);
          if (decodedJobs is Map<String, dynamic> && decodedJobs['jobs'] is List) {
            parsedJobs = decodedJobs['jobs'] as List<dynamic>;
          } else if (decodedJobs is List) {
            parsedJobs = decodedJobs;
          }
        }
      } catch (_) {}

      if (!mounted) return;
      setState(() {
        _online = true;
        _telemetryRaw = telem;
        _report = parsedReport;
        _jobs = parsedJobs;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _online = false;
        _errorText = e.toString();
      });
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _triggerRun() async {
    setState(() => _loading = true);
    try {
      final resp = await _client
          .post(
            Uri.parse('$_baseUrl/run'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'weights': {
                'freq': _freq,
                'recency': _recency,
                'gap': _gap,
                'pair': _pair,
              },
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('POST /run -> ${resp.statusCode}')),
      );
      await refreshAll();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Run failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _recordCandidateWeights() {
    final profile = _report['profile'] is Map<String, dynamic>
        ? _report['profile'] as Map<String, dynamic>
        : <String, dynamic>{};
    final baseOverlap = (profile['backtest_top18_overlap'] as num?)?.toDouble() ?? 0.0;
    final sum = _freq + _recency + _gap + _pair;
    final normalizedGap = sum == 0 ? 0.0 : _gap / sum;
    final projectedOverlap = (baseOverlap * 0.85 + normalizedGap * 0.08).clamp(0.0, 1.0);

    setState(() {
      _experimentLog.insert(0, {
        'cycle': _report['cycle'] ?? '-',
        'freq': _freq.toStringAsFixed(2),
        'recency': _recency.toStringAsFixed(2),
        'gap': _gap.toStringAsFixed(2),
        'pair': _pair.toStringAsFixed(2),
        'projected_overlap': projectedOverlap.toStringAsFixed(4),
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _buildReportTab(),
      _buildAlgoLabTab(),
      _buildJobsTab(),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('SEQ Station'),
        actions: [
          IconButton(
            tooltip: 'Toggle theme',
            onPressed: widget.onToggleTheme,
            icon: Icon(
              widget.themeMode == ThemeMode.dark
                  ? Icons.light_mode
                  : Icons.dark_mode,
            ),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : refreshAll,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_isDegraded)
            MaterialBanner(
              backgroundColor: Theme.of(context).colorScheme.errorContainer,
              content: Text(
                'CAUTION: ${_online ? "Telemetry degraded" : "Daemon offline"} '
                '(${_errorText ?? _telemetryRaw ?? "no X-Seqd-Telemetry header"})',
              ),
              actions: [
                TextButton(
                  onPressed: refreshAll,
                  child: const Text('RETRY'),
                ),
              ],
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _urlController,
                    decoration: const InputDecoration(
                      labelText: 'Daemon URL',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _loading ? null : _triggerRun,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Run'),
                ),
              ],
            ),
          ),
          Expanded(child: pages[_tabIndex]),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.analytics), label: 'Report'),
          NavigationDestination(icon: Icon(Icons.tune), label: 'Algo Lab'),
          NavigationDestination(icon: Icon(Icons.list_alt), label: 'Jobs'),
        ],
      ),
    );
  }

  Widget _buildReportTab() {
    if (_report.isEmpty) {
      return Center(
        child: Text(
          _loading ? 'Loading /report...' : 'No report loaded yet.',
        ),
      );
    }
    final profile = _report['profile'] is Map<String, dynamic>
        ? _report['profile'] as Map<String, dynamic>
        : <String, dynamic>{};
    final rag = _report['rag_comparison'] is Map<String, dynamic>
        ? _report['rag_comparison'] as Map<String, dynamic>
        : <String, dynamic>{};

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Card(
          child: ListTile(
            title: Text('State: ${_report['os_sandbox_state'] ?? '-'}'),
            subtitle: Text(
              'Cycle: ${_report['cycle'] ?? '-'}  |  '
              'Unique Memory: ${_report['memory_unique_count'] ?? '-'}  |  '
              'Uploads: ${_report['uploaded_count'] ?? '-'}',
            ),
          ),
        ),
        Card(
          child: ListTile(
            title: Text('Profile: ${profile['name'] ?? '-'}'),
            subtitle: Text(
              'Top-18 Overlap: ${profile['backtest_top18_overlap'] ?? '-'}  |  '
              'Avg Jaccard: ${rag['avg_max_jaccard'] ?? '-'}',
            ),
          ),
        ),
        if (_telemetryRaw != null)
          Card(
            child: ListTile(
              title: const Text('X-Seqd-Telemetry'),
              subtitle: Text(_telemetryRaw!),
            ),
          ),
        const SizedBox(height: 8),
        const Text('Raw Report JSON', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
          ),
          child: SelectableText(
            const JsonEncoder.withIndent('  ').convert(_report),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _buildAlgoLabTab() {
    Widget sliderRow(String label, double value, ValueChanged<double> onChanged) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$label: ${value.toStringAsFixed(2)}'),
          Slider(value: value, min: 0.0, max: 1.0, onChanged: onChanged),
        ],
      );
    }

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Candidate Weight Explorer',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
                const SizedBox(height: 8),
                sliderRow('Frequency', _freq, (v) => setState(() => _freq = v)),
                sliderRow('Recency', _recency, (v) => setState(() => _recency = v)),
                sliderRow('Gap', _gap, (v) => setState(() => _gap = v)),
                sliderRow('Pair', _pair, (v) => setState(() => _pair = v)),
                Row(
                  children: [
                    FilledButton(
                      onPressed: _recordCandidateWeights,
                      child: const Text('Log Candidate'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _loading ? null : _triggerRun,
                      child: const Text('Send to /run'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        ..._experimentLog.map(
          (row) => Card(
            child: ListTile(
              title: Text(
                'f=${row['freq']} r=${row['recency']} g=${row['gap']} p=${row['pair']}',
              ),
              subtitle: Text(
                'cycle=${row['cycle']}  |  projected_overlap=${row['projected_overlap']}',
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildJobsTab() {
    if (_jobs.isEmpty) {
      return const Center(child: Text('No jobs returned from /jobs.'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _jobs.length,
      itemBuilder: (context, index) {
        final item = _jobs[index];
        return Card(
          child: ListTile(
            title: Text('Job #${index + 1}'),
            subtitle: Text(jsonEncode(item)),
          ),
        );
      },
    );
  }
}
