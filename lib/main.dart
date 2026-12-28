import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

void main() => runApp(const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: SeqClientShell(),
    ));

class SeqClientShell extends StatefulWidget {
  const SeqClientShell({super.key});

  @override
  State<SeqClientShell> createState() => _SeqClientShellState();
}

class _SeqClientShellState extends State<SeqClientShell> {
  static const String baseUrl = 'http://127.0.0.1:8810';
  int index = 0;

  @override
  Widget build(BuildContext context) {
    final pages = [
      const SeqClientScreen(baseUrl: baseUrl),
      const ImportDrawsScreen(baseUrl: baseUrl),
    ];

    return Scaffold(
      body: pages[index],
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (i) => setState(() => index = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.auto_graph), label: 'Run & Tiers'),
          NavigationDestination(icon: Icon(Icons.upload_file), label: 'Import Draws'),
        ],
      ),
    );
  }
}

class SeqClientScreen extends StatefulWidget {
  const SeqClientScreen({super.key, required this.baseUrl});

  final String baseUrl;

  @override
  State<SeqClientScreen> createState() => _SeqClientScreenState();
}

class _SeqClientScreenState extends State<SeqClientScreen> {
  Map<String, dynamic>? status;
  Map<String, dynamic>? report;
  Map<String, dynamic>? telemetry;
  String? lastExportPath;
  String jobState = '';
  bool busy = false;
  String error = '';

  @override
  void initState() {
    super.initState();
    refreshAll();
  }

  Future<void> refreshAll() async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final stRes = await http
          .get(Uri.parse('${widget.baseUrl}/status'))
          .timeout(const Duration(seconds: 10));
      final rpRes = await http
          .get(Uri.parse('${widget.baseUrl}/report'))
          .timeout(const Duration(seconds: 10));

      Map<String, dynamic>? parsedReport;
      if (rpRes.statusCode == 200) {
        parsedReport = jsonDecode(rpRes.body) as Map<String, dynamic>;
      }

      Map<String, dynamic>? parsedTelem;
      final rawTelem = rpRes.headers['x-seqd-telemetry'];
      if (rawTelem != null && rawTelem.isNotEmpty) {
        try {
          parsedTelem = jsonDecode(rawTelem) as Map<String, dynamic>;
        } catch (_) {
          parsedTelem = null;
        }
      }

      if (parsedTelem == null && parsedReport != null) {
        final tiers = (parsedReport['tiers'] as Map<String, dynamic>?) ?? {};
        final t100 = (tiers['best_up_to_100'] as List<dynamic>?) ?? [];
        parsedTelem = {
          'stale': false,
          'degraded': t100.length < 100,
          'tier_100_count': t100.length,
        };
      }

      setState(() {
        status = stRes.statusCode == 200 ? jsonDecode(stRes.body) as Map<String, dynamic> : null;
        report = parsedReport;
        telemetry = parsedTelem;
      });
    } catch (e) {
      setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> runCycleAsync() async {
    setState(() {
      busy = true;
      error = '';
      jobState = 'submitting...';
    });
    try {
      final submit = await http
          .post(
            Uri.parse('${widget.baseUrl}/jobs'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'type': 'run',
              'payload': {'length': 8, 'runs': 10, 'add_batches': 2, 'seed': 42, 'ai': false},
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (submit.statusCode != 202) {
        throw Exception('POST /jobs failed (${submit.statusCode}): ${submit.body}');
      }
      final jobId = ((jsonDecode(submit.body) as Map<String, dynamic>)['job']
          as Map<String, dynamic>)['id'] as String;

      var done = false;
      for (var i = 0; i < 45; i++) {
        await Future.delayed(const Duration(seconds: 2));
        final poll = await http
            .get(Uri.parse('${widget.baseUrl}/jobs/$jobId'))
            .timeout(const Duration(seconds: 10));
        if (poll.statusCode != 200) continue;
        final job = (jsonDecode(poll.body) as Map<String, dynamic>)['job'] as Map<String, dynamic>;
        final st = job['status'] as String? ?? '';
        if (mounted) setState(() => jobState = '$jobId: $st');
        if (st == 'completed') {
          done = true;
          break;
        }
        if (st == 'failed') {
          throw Exception('Job failed: ${job['error']}');
        }
      }
      if (!done) {
        throw Exception('Timed out waiting for $jobId');
      }
      await refreshAll();
    } catch (e) {
      setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> exportCsv() async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final res = await http
          .get(Uri.parse('${widget.baseUrl}/export?scope=tiers&format=csv'))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) {
        throw Exception('GET /export failed (${res.statusCode})');
      }
      final dir = await getApplicationDocumentsDirectory();
      final cycle = report?['cycle'] ?? 'latest';
      final file = File('${dir.path}/seq_tiers_cycle_$cycle.csv');
      await file.writeAsString(res.body);
      setState(() => lastExportPath = file.path);
    } catch (e) {
      setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tiers = (report?['tiers'] as Map<String, dynamic>?) ?? {};
    final top10 = (tiers['best_5_10'] as List<dynamic>?) ?? [];
    final uptime = status?['uptime_sec'] ?? '-';
    final version = status?['version'] ?? '-';
    final uniqueMem = report?['memory_unique_count'] ?? '-';
    final isStale = telemetry?['stale'] == true;
    final isDegraded = telemetry?['degraded'] == true;
    final tier100 = telemetry?['tier_100_count'] ?? '-';

    return Scaffold(
      appBar: AppBar(title: const Text('Seqd v0.5 Flutter Client')),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ElevatedButton(onPressed: busy ? null : runCycleAsync, child: const Text('Run Job (10+2)')),
                OutlinedButton(onPressed: busy ? null : refreshAll, child: const Text('Refresh Status')),
                FilledButton.tonal(onPressed: busy ? null : exportCsv, child: const Text('Export CSV')),
              ],
            ),
            const SizedBox(height: 8),
            Text('seqd: $version | uptime: ${uptime}s | unique memory: $uniqueMem'),
            if (isStale || isDegraded)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'CAUTION  stale=$isStale  degraded=$isDegraded  tier100=$tier100',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            if (jobState.isNotEmpty) Text('Job: $jobState', style: const TextStyle(fontSize: 12)),
            if (lastExportPath != null)
              Text('Saved CSV: $lastExportPath', style: const TextStyle(fontSize: 12)),
            if (error.isNotEmpty)
              Text('Error: $error', style: const TextStyle(color: Colors.red)),
            const Divider(),
            Expanded(
              child: ListView.builder(
                itemCount: top10.length,
                itemBuilder: (_, i) {
                  final row = top10[i] as Map<String, dynamic>;
                  final nums = (row['numbers'] as List<dynamic>? ?? []).join('  ');
                  return ListTile(
                    dense: true,
                    title: Text(nums),
                    subtitle: Text('Score: ${row['score']}'),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ImportDrawsScreen extends StatefulWidget {
  const ImportDrawsScreen({super.key, required this.baseUrl});

  final String baseUrl;

  @override
  State<ImportDrawsScreen> createState() => _ImportDrawsScreenState();
}

class _ImportDrawsScreenState extends State<ImportDrawsScreen> {
  final filenameCtrl = TextEditingController(text: 'past_draws.csv');
  final contentCtrl = TextEditingController(
    text: '3,14,22,39,51,67,74,80\n1,9,18,27,44,55,66,79',
  );

  bool busy = false;
  String result = '';
  String error = '';

  @override
  void dispose() {
    filenameCtrl.dispose();
    contentCtrl.dispose();
    super.dispose();
  }

  Future<void> submitImportJob() async {
    final content = contentCtrl.text.trim();
    if (content.isEmpty) {
      setState(() => error = 'Paste at least one 7- or 8-number draw first.');
      return;
    }

    setState(() {
      busy = true;
      error = '';
      result = '';
    });

    try {
      final submit = await http
          .post(
            Uri.parse('${widget.baseUrl}/jobs'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'type': 'import',
              'payload': {
                'filename': filenameCtrl.text.trim().isEmpty ? 'past_draws.csv' : filenameCtrl.text.trim(),
                'content': content,
              },
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (submit.statusCode != 202) {
        throw Exception('POST /jobs failed (${submit.statusCode}): ${submit.body}');
      }
      final jobId = ((jsonDecode(submit.body) as Map<String, dynamic>)['job']
          as Map<String, dynamic>)['id'] as String;

      Map<String, dynamic>? finalJob;
      for (var i = 0; i < 30; i++) {
        await Future.delayed(const Duration(seconds: 1));
        final poll = await http
            .get(Uri.parse('${widget.baseUrl}/jobs/$jobId'))
            .timeout(const Duration(seconds: 10));
        if (poll.statusCode != 200) continue;
        final job = (jsonDecode(poll.body) as Map<String, dynamic>)['job'] as Map<String, dynamic>;
        final st = job['status'] as String? ?? '';
        if (st == 'completed') {
          finalJob = job;
          break;
        }
        if (st == 'failed') {
          throw Exception('Import job failed: ${job['error']}');
        }
      }
      if (finalJob == null) {
        throw Exception('Timed out waiting for $jobId');
      }
      final resMap = (finalJob['result'] as Map<String, dynamic>?) ?? {};
      setState(() => result = resMap['output']?.toString() ?? jsonEncode(finalJob));
    } catch (e) {
      setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Import Past Draws')),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: filenameCtrl,
              decoration: const InputDecoration(
                labelText: 'Filename (.csv, .txt, or .jsonl)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: TextField(
                controller: contentCtrl,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                decoration: const InputDecoration(
                  labelText: 'Draws (7–8 unique numbers from 1–80 per line)',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(height: 10),
            ElevatedButton.icon(
              onPressed: busy ? null : submitImportJob,
              icon: const Icon(Icons.cloud_upload),
              label: Text(busy ? 'Importing...' : 'Queue Import Job'),
            ),
            if (error.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Error: $error', style: const TextStyle(color: Colors.red)),
            ],
            if (result.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(result, style: const TextStyle(fontSize: 12)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
