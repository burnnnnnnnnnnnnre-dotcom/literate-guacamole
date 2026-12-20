import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

// ---------------------------------------------------------------------------
// TODO: replace with your own GitHub username and repository name.
// The repo must be PUBLIC for the raw URL to work without a token.
// ---------------------------------------------------------------------------
const String kSummariesUrl =
    'https://raw.githubusercontent.com/burnnnnnnnnnnnnre-dotcom/literate-guacamole/main/summaries.json';

// Live status published by the backend job (see summarize.py), used by the Console tab.
const String kStatusUrl =
    'https://raw.githubusercontent.com/burnnnnnnnnnnnnre-dotcom/literate-guacamole/status/status.json';

// Palette: ink-black ground, parchment text, oxidized-copper accent.
const Color _ink = Color(0xFF0C0F12);
const Color _panel = Color(0xFF141A1F);
const Color _rule = Color(0xFF26313A);
const Color _parchment = Color(0xFFE9E4D6);
const Color _muted = Color(0xFF8E9A9C);
const Color _copper = Color(0xFF6FB7A5);
const Color _alert = Color(0xFFE08A6B);

const String _serif = 'serif';

void main() => runApp(const OpenBoreApp());

class OpenBoreApp extends StatelessWidget {
  const OpenBoreApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: _copper,
      brightness: Brightness.dark,
    ).copyWith(
      surface: _ink,
      primary: _copper,
      onSurface: _parchment,
    );

    return MaterialApp(
      title: 'Church of the Open Bore',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: _ink,
        dividerColor: _rule,
      ),
      home: const Shell(),
    );
  }
}

// ----------------------------------------------------------------------------
// Data
// ----------------------------------------------------------------------------

List<String> _strings(dynamic v) =>
    v is List ? v.map((e) => e.toString()).toList() : <String>[];

class Summary {
  final String id;
  final String date;
  final String service;
  final String title;
  final String videoUrl;
  final String tldr;
  final List<String> scriptures;
  final List<String> takeaways;
  final List<String> themes;

  Summary.fromJson(Map<String, dynamic> j)
      : id = '${j['id'] ?? ''}',
        date = '${j['date'] ?? ''}',
        service = '${j['service'] ?? 'Service'}',
        title = '${j['title'] ?? ''}',
        videoUrl = '${j['video_url'] ?? ''}',
        tldr = '${j['tldr'] ?? ''}',
        scriptures = _strings(j['scriptures']),
        takeaways = _strings(j['key_takeaways']),
        themes = _strings(j['rhetorical_themes']);
}

String _prettyDate(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  const months = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];
  return '${months[d.month - 1]} ${d.day}, ${d.year}';
}

/// Splits "Heading - explanation" into its two parts.
List<String> _splitHead(String s) {
  final i = s.indexOf(' - ');
  if (i < 0) return [s, ''];
  return [s.substring(0, i), s.substring(i + 3)];
}

// ----------------------------------------------------------------------------
// Home
// ----------------------------------------------------------------------------

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late Future<List<Summary>> _future = _load();

  Future<List<Summary>> _load() async {
    // Cache-buster so a fresh summary shows up right after it's committed.
    final uri = Uri.parse(
        '$kSummariesUrl?t=${DateTime.now().millisecondsSinceEpoch}');
    final res = await http.get(uri).timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw Exception('Server returned ${res.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    final list = decoded is Map ? decoded['summaries'] : decoded;
    if (list is! List) throw Exception('Unexpected data format');
    return list
        .whereType<Map>()
        .map((m) => Summary.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  Future<void> _refresh() async {
    final f = _load();
    setState(() {
      _future = f;
    });
    await f.catchError((_) => <Summary>[]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _refresh,
          color: _copper,
          backgroundColor: _panel,
          child: FutureBuilder<List<Summary>>(
            future: _future,
            builder: (context, snap) {
              final children = <Widget>[const _Header()];

              if (snap.connectionState != ConnectionState.done) {
                children.add(const Padding(
                  padding: EdgeInsets.only(top: 80),
                  child: Center(
                    child: CircularProgressIndicator(color: _copper),
                  ),
                ));
              } else if (snap.hasError) {
                children.add(const _Notice(
                  title: "Couldn't load summaries",
                  body:
                      'Check your internet connection, then pull down to try again.',
                ));
              } else if (snap.data!.isEmpty) {
                children.add(const _Notice(
                  title: 'No summaries yet',
                  body:
                      'The first one appears after the next service has been processed. Pull down to check again.',
                ));
              } else {
                final data = snap.data!;
                for (var i = 0; i < data.length; i++) {
                  children.add(
                    SummaryEntry(
                      key: ValueKey(data[i].id),
                      summary: data[i],
                      initiallyExpanded: i == 0,
                    ),
                  );
                }
              }

              return ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(22, 20, 22, 40),
                children: children,
              );
            },
          ),
        ),
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// Header: concentric "bore" rings + title
// ----------------------------------------------------------------------------

class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 28),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 52,
            height: 52,
            child: CustomPaint(painter: _BorePainter()),
          ),
          const SizedBox(width: 16),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Church of the Open Bore',
                  style: TextStyle(
                    fontFamily: _serif,
                    fontSize: 25,
                    height: 1.15,
                    fontWeight: FontWeight.w600,
                    color: _parchment,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  'Weekly service summaries',
                  style: TextStyle(fontSize: 14, color: _muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BorePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2 - 1;
    for (var i = 0; i < 4; i++) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = Color.fromRGBO(111, 183, 165, 1.0 - i * 0.2);
      canvas.drawCircle(c, r * (1 - i * 0.26), paint);
    }
    canvas.drawCircle(c, r * 0.12, Paint()..color = _copper);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// ----------------------------------------------------------------------------
// One service
// ----------------------------------------------------------------------------

class SummaryEntry extends StatelessWidget {
  final Summary summary;
  final bool initiallyExpanded;

  const SummaryEntry({
    super.key,
    required this.summary,
    required this.initiallyExpanded,
  });

  @override
  Widget build(BuildContext context) {
    final s = summary;
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: _rule)),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 28),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          iconColor: _copper,
          collapsedIconColor: _muted,
          title: Text(
            _prettyDate(s.date),
            style: const TextStyle(
              fontFamily: _serif,
              fontSize: 21,
              fontWeight: FontWeight.w600,
              color: _parchment,
            ),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              s.service,
              style: const TextStyle(fontSize: 14, color: _muted),
            ),
          ),
          children: [
            if (s.title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: Text(
                  s.title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontStyle: FontStyle.italic,
                    color: _muted,
                  ),
                ),
              ),
            _Section(
              title: 'TL;DR',
              child: Container(
                padding: const EdgeInsets.only(left: 14),
                decoration: const BoxDecoration(
                  border: Border(left: BorderSide(color: _copper, width: 2)),
                ),
                child: Text(
                  s.tldr,
                  style: const TextStyle(
                    fontFamily: _serif,
                    fontSize: 17,
                    height: 1.55,
                    color: _parchment,
                  ),
                ),
              ),
            ),
            if (s.scriptures.isNotEmpty)
              _Section(
                title: 'Scriptures',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final v in s.scriptures) _HeadedLine(text: v),
                  ],
                ),
              ),
            if (s.takeaways.isNotEmpty)
              _Section(
                title: 'Key Takeaways',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final t in s.takeaways) _Dash(text: t),
                  ],
                ),
              ),
            if (s.themes.isNotEmpty)
              _Section(
                title: 'Rhetorical Themes',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final t in s.themes) _HeadedLine(text: t),
                  ],
                ),
              ),
            if (s.videoUrl.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => launchUrl(
                    Uri.parse(s.videoUrl),
                    mode: LaunchMode.externalApplication,
                  ),
                  icon: const Icon(Icons.play_circle_outline, color: _copper),
                  label: const Text(
                    'Watch the recording',
                    style: TextStyle(color: _copper),
                  ),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  final String title;
  final Widget child;

  const _Section({required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontFamily: _serif,
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: _copper,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

/// "Heading - explanation": bold parchment heading, muted explanation below.
class _HeadedLine extends StatelessWidget {
  final String text;

  const _HeadedLine({required this.text});

  @override
  Widget build(BuildContext context) {
    final parts = _splitHead(text);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            parts[0],
            style: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w600,
              height: 1.35,
              color: _parchment,
            ),
          ),
          if (parts[1].isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                parts[1],
                style: const TextStyle(
                  fontSize: 14.5,
                  height: 1.45,
                  color: _muted,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Dash extends StatelessWidget {
  final String text;

  const _Dash({required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(right: 10),
            child: Text('–', style: TextStyle(color: _copper, fontSize: 15.5)),
          ),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 15.5,
                height: 1.45,
                color: _parchment,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  final String title;
  final String body;

  const _Notice({required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontFamily: _serif,
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: _parchment,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            body,
            style: const TextStyle(fontSize: 15, height: 1.5, color: _muted),
          ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// Shell: bottom navigation between Summaries and Console
// ----------------------------------------------------------------------------

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          const HomePage(),
          ConsolePage(active: _tab == 1),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        backgroundColor: _panel,
        indicatorColor: const Color(0xFF1F3A35),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.menu_book_outlined),
            selectedIcon: Icon(Icons.menu_book),
            label: 'Summaries',
          ),
          NavigationDestination(
            icon: Icon(Icons.terminal),
            label: 'Console',
          ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// Console: live view of what the background job is doing
// ----------------------------------------------------------------------------

class LogLine {
  final String time;
  final String msg;
  LogLine(this.time, this.msg);
}

class ConsoleStatus {
  final String state; // running | idle | error
  final String step;
  final String source;
  final String runUrl;
  final double progress;
  final DateTime? updated;
  final List<LogLine> log;

  ConsoleStatus.fromJson(Map<String, dynamic> j)
      : state = '${j['state'] ?? 'idle'}',
        step = '${j['step'] ?? ''}',
        source = '${j['source'] ?? ''}',
        runUrl = '${j['run_url'] ?? ''}',
        progress = ((j['progress'] ?? 0) as num).toDouble().clamp(0.0, 1.0),
        updated = DateTime.tryParse('${j['updated'] ?? ''}'),
        log = (j['log'] is List)
            ? (j['log'] as List)
                .whereType<Map>()
                .map((m) => LogLine('${m['t'] ?? ''}', '${m['msg'] ?? ''}'))
                .toList()
            : <LogLine>[];
}

String _ago(DateTime? d) {
  if (d == null) return 'never';
  final secs = DateTime.now().difference(d).inSeconds;
  if (secs < 10) return 'just now';
  if (secs < 60) return '${secs}s ago';
  if (secs < 3600) return '${secs ~/ 60} min ago';
  if (secs < 86400) return '${secs ~/ 3600} h ago';
  return '${secs ~/ 86400} d ago';
}

class ConsolePage extends StatefulWidget {
  final bool active;
  const ConsolePage({super.key, required this.active});

  @override
  State<ConsolePage> createState() => _ConsolePageState();
}

class _ConsolePageState extends State<ConsolePage> {
  ConsoleStatus? _status;
  bool _loading = true;
  bool _missing = false;
  bool _offline = false;
  Timer? _timer;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    if (widget.active) _start();
  }

  @override
  void didUpdateWidget(ConsolePage old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _start();
    if (!widget.active && old.active) _stop();
  }

  void _start() {
    _fetch();
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _fetch());
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _stop();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    try {
      final uri = Uri.parse(
          '$kStatusUrl?t=${DateTime.now().millisecondsSinceEpoch}');
      final res = await http.get(uri).timeout(const Duration(seconds: 15));
      if (!mounted) return;
      if (res.statusCode == 404) {
        setState(() {
          _missing = true;
          _offline = false;
          _loading = false;
        });
        return;
      }
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      final j = jsonDecode(utf8.decode(res.bodyBytes));
      final atBottom = !_scroll.hasClients ||
          _scroll.position.maxScrollExtent - _scroll.offset < 60;
      setState(() {
        _status = ConsoleStatus.fromJson(Map<String, dynamic>.from(j as Map));
        _missing = false;
        _offline = false;
        _loading = false;
      });
      if (atBottom) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scroll.hasClients) {
            _scroll.jumpTo(_scroll.position.maxScrollExtent);
          }
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _offline = true;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = _status;
    final Widget body;

    if (_loading) {
      body = const Center(child: CircularProgressIndicator(color: _copper));
    } else if (st == null) {
      body = _Notice(
        title: _missing ? 'No runs yet' : "Couldn't reach GitHub",
        body: _missing
            ? 'The job runs on its own after each service, about 9 to 11 PM Eastern on Sundays and Wednesdays. Its live progress will show up here.'
            : 'Check your internet connection. This page retries every few seconds.',
      );
    } else {
      body = _buildStatus(st);
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Console',
              style: TextStyle(
                fontFamily: _serif,
                fontSize: 25,
                fontWeight: FontWeight.w600,
                color: _parchment,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'What the background job is doing',
              style: TextStyle(fontSize: 14, color: _muted),
            ),
            const SizedBox(height: 22),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }

  Widget _buildStatus(ConsoleStatus st) {
    final stale = st.state == 'running' &&
        st.updated != null &&
        DateTime.now().difference(st.updated!).inMinutes > 75;

    String label;
    Color color;
    if (stale) {
      label = 'Stalled';
      color = _alert;
    } else if (st.state == 'running') {
      label = 'Running';
      color = _copper;
    } else if (st.state == 'error') {
      label = 'Finished with errors';
      color = _alert;
    } else {
      label = 'Idle';
      color = _muted;
    }

    final value = st.state == 'running' && !stale ? st.progress : 1.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w600, color: color),
            ),
            const Spacer(),
            Text(
              _offline
                  ? 'Offline, last update ${_ago(st.updated)}'
                  : 'Updated ${_ago(st.updated)}',
              style: const TextStyle(fontSize: 13, color: _muted),
            ),
          ],
        ),
        const SizedBox(height: 14),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: value,
            minHeight: 6,
            color: color,
            backgroundColor: _rule,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                st.step.isEmpty ? '-' : st.step,
                style: const TextStyle(
                    fontSize: 15.5, height: 1.35, color: _parchment),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              '${(value * 100).round()}%',
              style: const TextStyle(fontSize: 15.5, color: _muted),
            ),
          ],
        ),
        if (st.source.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'Source: ${st.source}',
              style: const TextStyle(fontSize: 13, color: _muted),
            ),
          ),
        const SizedBox(height: 18),
        Expanded(
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF080A0C),
              border: Border.all(color: _rule),
              borderRadius: BorderRadius.circular(4),
            ),
            child: st.log.isEmpty
                ? const Text('No log lines yet.',
                    style: TextStyle(color: _muted, fontFamily: 'monospace'))
                : ListView.builder(
                    controller: _scroll,
                    itemCount: st.log.length,
                    itemBuilder: (context, i) {
                      final l = st.log[i];
                      final bad = l.msg.startsWith('ERROR') ||
                          l.msg.contains('error');
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text.rich(
                          TextSpan(children: [
                            TextSpan(
                              text: '${l.time}  ',
                              style: const TextStyle(color: _muted),
                            ),
                            TextSpan(
                              text: l.msg,
                              style: TextStyle(
                                  color: bad ? _alert : _parchment),
                            ),
                          ]),
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12.5,
                            height: 1.4,
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
        if (st.runUrl.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => launchUrl(
                Uri.parse(st.runUrl),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(Icons.open_in_new, size: 18, color: _copper),
              label: const Text(
                'Open full logs on GitHub',
                style: TextStyle(color: _copper),
              ),
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
            ),
          ),
      ],
    );
  }
}
