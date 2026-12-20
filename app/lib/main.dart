import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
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

const String kRepo = 'burnnnnnnnnnnnnre-dotcom/literate-guacamole';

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

Future<List<Summary>> fetchSummaries() async {
  // Cache-buster so a fresh summary shows up right after it's committed.
  final uri =
      Uri.parse('$kSummariesUrl?t=${DateTime.now().millisecondsSinceEpoch}');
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

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late Future<List<Summary>> _future = _load();

  Future<List<Summary>> _load() => fetchSummaries();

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
          CalendarPage(
            active: _tab == 1,
            onOpenConsole: () => setState(() => _tab = 2),
          ),
          ConsolePage(active: _tab == 2),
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
            icon: Icon(Icons.calendar_month_outlined),
            selectedIcon: Icon(Icons.calendar_month),
            label: 'Calendar',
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

/// With a saved token the status is read straight from GitHub's API (live).
/// Without one it comes from the public raw copy, which GitHub caches for up to
/// about 5 minutes.
Future<http.Response> _getStatus(String? token) {
  if (token != null && token.isNotEmpty) {
    return http.get(
      Uri.parse('https://api.github.com/repos/$kRepo/contents/status.json?ref=status'),
      headers: {
        'Authorization': 'Bearer $token',
        'Accept': 'application/vnd.github.raw+json',
        'X-GitHub-Api-Version': '2022-11-28',
      },
    ).timeout(const Duration(seconds: 15));
  }
  return http
      .get(Uri.parse('$kStatusUrl?t=${DateTime.now().millisecondsSinceEpoch}'))
      .timeout(const Duration(seconds: 15));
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
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString(_tokenKey);
      var res = await _getStatus(token);
      if (token != null && (res.statusCode == 401 || res.statusCode == 403)) {
        res = await _getStatus(null); // bad token: fall back to the public copy
      }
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

// ----------------------------------------------------------------------------
// Calendar: browse by day, start a manual run for any day or link
// ----------------------------------------------------------------------------

const String _tokenKey = 'github_token';

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

const List<String> _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];
const List<String> _weekdayShort = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// Starts the summarize workflow on GitHub. Returns an error message, or null on success.
Future<String?> dispatchRun(String token, Map<String, String> inputs) async {
  try {
    final res = await http
        .post(
          Uri.parse(
              'https://api.github.com/repos/$kRepo/actions/workflows/summarize.yml/dispatches'),
          headers: {
            'Authorization': 'Bearer $token',
            'Accept': 'application/vnd.github+json',
            'X-GitHub-Api-Version': '2022-11-28',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'ref': 'main', 'inputs': inputs}),
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode == 204) return null;
    if (res.statusCode == 401) {
      return 'GitHub rejected the token. It may have expired, so paste a new one.';
    }
    if (res.statusCode == 403 || res.statusCode == 404) {
      return "That token can't start the job. It needs Actions: Read and write on this repository.";
    }
    return 'GitHub returned ${res.statusCode}. Try again in a moment.';
  } catch (_) {
    return "Couldn't reach GitHub. Check your internet connection and try again.";
  }
}

class CalendarPage extends StatefulWidget {
  final bool active;
  final VoidCallback onOpenConsole;
  const CalendarPage(
      {super.key, required this.active, required this.onOpenConsole});

  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage> {
  Map<String, List<Summary>> _byDate = {};
  bool _loading = true;
  bool _failed = false;
  bool _servicesOnly = true; // toggle: Sundays + Wednesdays vs full month
  late DateTime _month;
  late DateTime _selected;
  String? _token;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month);
    _selected = _dateOnly(now);
    _loadToken();
    _load();
  }

  @override
  void didUpdateWidget(CalendarPage old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _load();
  }

  Future<void> _loadToken() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) setState(() => _token = prefs.getString(_tokenKey));
  }

  Future<void> _load() async {
    try {
      final all = await fetchSummaries();
      final map = <String, List<Summary>>{};
      for (final s in all) {
        map.putIfAbsent(s.date, () => []).add(s);
      }
      if (!mounted) return;
      setState(() {
        _byDate = map;
        _loading = false;
        _failed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  List<Summary> _on(DateTime d) => _byDate[_iso(d)] ?? const [];

  bool _has(DateTime d, String needle) =>
      _on(d).any((s) => s.service.toLowerCase().contains(needle));

  void _shiftMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta);
    });
  }

  // ---- token + run actions ------------------------------------------------

  Future<void> _editToken() async {
    final controller = TextEditingController(text: _token ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _panel,
        title: const Text('Start jobs from this phone',
            style: TextStyle(fontFamily: _serif, color: _parchment)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Paste a GitHub token that only has Actions: Read and write on this repository. It stays on this phone and is only sent to GitHub.',
              style: TextStyle(fontSize: 13.5, height: 1.45, color: _muted),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              obscureText: true,
              style: const TextStyle(color: _parchment),
              decoration: const InputDecoration(
                hintText: 'github_pat_...',
                hintStyle: TextStyle(color: _muted),
              ),
            ),
          ],
        ),
        actions: [
          if (_token != null)
            TextButton(
              onPressed: () => Navigator.pop(ctx, ''),
              child: const Text('Remove', style: TextStyle(color: _alert)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: _muted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Save', style: TextStyle(color: _copper)),
          ),
        ],
      ),
    );
    if (result == null) return;
    final prefs = await SharedPreferences.getInstance();
    if (result.isEmpty) {
      await prefs.remove(_tokenKey);
    } else {
      await prefs.setString(_tokenKey, result);
    }
    if (mounted) setState(() => _token = result.isEmpty ? null : result);
  }

  Future<bool> _ensureToken() async {
    if (_token == null) await _editToken();
    return _token != null;
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _run(Map<String, String> inputs, String startedMsg) async {
    if (!await _ensureToken()) return;
    final err = await dispatchRun(_token!, inputs);
    if (!mounted) return;
    if (err != null) {
      _toast(err);
      return;
    }
    _toast(startedMsg);
    widget.onOpenConsole();
  }

  Future<void> _checkDay() {
    final has = _on(_selected).isNotEmpty;
    return _run(
      {'date': _iso(_selected), 'force': has ? 'true' : 'false', 'count': '15'},
      'Started. Progress appears on the Console tab in a minute or two.',
    );
  }

  Future<void> _summarizeLink() async {
    final controller = TextEditingController();
    final link = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _panel,
        title: const Text('Summarize a specific video',
            style: TextStyle(fontFamily: _serif, color: _parchment)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Paste a Vimeo link, for example a one-off preaching that is not on the usual pages.',
              style: TextStyle(fontSize: 13.5, height: 1.45, color: _muted),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              keyboardType: TextInputType.url,
              style: const TextStyle(color: _parchment),
              decoration: const InputDecoration(
                hintText: 'https://vimeo.com/...',
                hintStyle: TextStyle(color: _muted),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: _muted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Summarize', style: TextStyle(color: _copper)),
          ),
        ],
      ),
    );
    if (link == null || link.isEmpty) return;
    if (!link.startsWith('https://vimeo.com/')) {
      _toast('That does not look like a Vimeo link. It should start with https://vimeo.com/');
      return;
    }
    await _run(
      {'video_url': link, 'force': 'true'},
      'Started. Progress appears on the Console tab in a minute or two.',
    );
  }

  // ---- UI -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: RefreshIndicator(
        onRefresh: _load,
        color: _copper,
        backgroundColor: _panel,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 32),
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Calendar',
                    style: TextStyle(
                      fontFamily: _serif,
                      fontSize: 25,
                      fontWeight: FontWeight.w600,
                      color: _parchment,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Job access token',
                  onPressed: _editToken,
                  icon: Icon(
                    _token == null ? Icons.key_off_outlined : Icons.key,
                    color: _token == null ? _muted : _copper,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            _buildToggle(),
            const SizedBox(height: 18),
            _buildMonthHeader(),
            const SizedBox(height: 8),
            if (_loading)
              const Padding(
                padding: EdgeInsets.only(top: 40),
                child: Center(child: CircularProgressIndicator(color: _copper)),
              )
            else ...[
              if (_failed)
                const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: Text(
                    "Couldn't load summaries, so days may look empty. Pull down to retry.",
                    style: TextStyle(fontSize: 13, color: _alert),
                  ),
                ),
              _servicesOnly ? _buildServiceRows() : _buildGrid(),
            ],
            const SizedBox(height: 22),
            _buildSelectedPanel(),
          ],
        ),
      ),
    );
  }

  Widget _buildToggle() {
    return SegmentedButton<bool>(
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(value: true, label: Text('Services')),
        ButtonSegment(value: false, label: Text('Full month')),
      ],
      selected: {_servicesOnly},
      onSelectionChanged: (v) => setState(() => _servicesOnly = v.first),
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? _ink : _parchment,
        ),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? _copper : Colors.transparent,
        ),
        side: const WidgetStatePropertyAll(BorderSide(color: _rule)),
      ),
    );
  }

  Widget _buildMonthHeader() {
    return Row(
      children: [
        IconButton(
          onPressed: () => _shiftMonth(-1),
          icon: const Icon(Icons.chevron_left, color: _parchment),
        ),
        Expanded(
          child: Text(
            '${_monthNames[_month.month - 1]} ${_month.year}',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: _serif,
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: _parchment,
            ),
          ),
        ),
        IconButton(
          onPressed: () => _shiftMonth(1),
          icon: const Icon(Icons.chevron_right, color: _parchment),
        ),
      ],
    );
  }

  // Full month: a normal calendar grid, a dot under days that have a summary.
  Widget _buildGrid() {
    final first = DateTime(_month.year, _month.month, 1);
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final lead = first.weekday % 7; // Sunday-first grid
    final today = _dateOnly(DateTime.now());

    final cells = <Widget>[];
    for (final w in const ['S', 'M', 'T', 'W', 'T', 'F', 'S']) {
      cells.add(Center(
        child: Text(w, style: const TextStyle(fontSize: 12.5, color: _muted)),
      ));
    }
    for (var i = 0; i < lead; i++) {
      cells.add(const SizedBox.shrink());
    }
    for (var day = 1; day <= daysInMonth; day++) {
      final d = DateTime(_month.year, _month.month, day);
      final selected = d == _selected;
      final has = _on(d).isNotEmpty;
      final isToday = d == today;
      cells.add(GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _selected = d),
        child: Container(
          margin: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: selected ? _copper : Colors.transparent,
            border: isToday && !selected
                ? Border.all(color: _copper, width: 1.2)
                : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                '$day',
                style: TextStyle(
                  fontSize: 15,
                  color: selected ? _ink : _parchment,
                  fontWeight: has ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
              const SizedBox(height: 3),
              Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: has
                      ? (selected ? _ink : _copper)
                      : Colors.transparent,
                ),
              ),
            ],
          ),
        ),
      ));
    }

    return GridView.count(
      crossAxisCount: 7,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      childAspectRatio: 1.0,
      children: cells,
    );
  }

  // Services: only Sundays (morning + night) and Wednesdays, plus any
  // one-off day that has a summary.
  Widget _buildServiceRows() {
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final today = _dateOnly(DateTime.now());
    final rows = <Widget>[];

    for (var day = 1; day <= daysInMonth; day++) {
      final d = DateTime(_month.year, _month.month, day);
      final isSun = d.weekday == DateTime.sunday;
      final isWed = d.weekday == DateTime.wednesday;
      final extra = !isSun && !isWed && _on(d).isNotEmpty;
      if (!isSun && !isWed && !extra) continue;

      final chips = <Widget>[];
      if (isSun) {
        chips.add(_slotChip('Morning', d, today,
            _has(d, 'morning') || _has(d, 'sunday service')));
        chips.add(_slotChip('Night', d, today, _has(d, 'night')));
      } else if (isWed) {
        chips.add(_slotChip('Night', d, today,
            _has(d, 'wednesday')));
      } else {
        chips.add(_slotChip('Special', d, today, true));
      }

      final selected = d == _selected;
      rows.add(GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _selected = d),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
          decoration: BoxDecoration(
            border: Border(
              top: const BorderSide(color: _rule),
              left: BorderSide(
                  color: selected ? _copper : Colors.transparent, width: 2),
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 78,
                child: Text(
                  '${_weekdayShort[d.weekday - 1]} ${_monthNames[d.month - 1].substring(0, 3)} ${d.day}',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: d == today ? FontWeight.w700 : FontWeight.w500,
                    color: _parchment,
                  ),
                ),
              ),
              Expanded(
                child: Wrap(spacing: 8, runSpacing: 6, children: chips),
              ),
            ],
          ),
        ),
      ));
    }

    if (rows.isEmpty) {
      return const Padding(
        padding: EdgeInsets.only(top: 16),
        child: Text('No services this month.',
            style: TextStyle(color: _muted)),
      );
    }
    return Column(children: rows);
  }

  Widget _slotChip(String label, DateTime d, DateTime today, bool done) {
    final past = d.isBefore(today);
    Color border;
    Color text;
    Color fill = Colors.transparent;
    String suffix;
    if (done) {
      border = _copper;
      text = _copper;
      fill = const Color(0xFF16302B);
      suffix = ' ✓';
    } else if (past) {
      border = _alert;
      text = _alert;
      suffix = ' missing';
    } else {
      border = _rule;
      text = _muted;
      suffix = '';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: fill,
        border: Border.all(color: border),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text('$label$suffix',
          style: TextStyle(fontSize: 13, color: text)),
    );
  }

  Widget _buildSelectedPanel() {
    final list = _on(_selected);
    final label =
        '${_monthNames[_selected.month - 1]} ${_selected.day}, ${_selected.year}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          height: 1,
          color: _rule,
          margin: const EdgeInsets.only(bottom: 16),
        ),
        Text(
          label,
          style: const TextStyle(
            fontFamily: _serif,
            fontSize: 20,
            fontWeight: FontWeight.w600,
            color: _parchment,
          ),
        ),
        const SizedBox(height: 10),
        if (list.isEmpty)
          const Text(
            'No summary for this day yet.',
            style: TextStyle(fontSize: 15, color: _muted),
          )
        else
          for (final s in list)
            SummaryEntry(
              key: ValueKey('cal-${s.id}'),
              summary: s,
              initiallyExpanded: true,
            ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 4,
          children: [
            OutlinedButton.icon(
              onPressed: _checkDay,
              icon: const Icon(Icons.search, size: 18, color: _copper),
              label: Text(
                list.isEmpty ? 'Check Vimeo for this day' : 'Re-run this day',
                style: const TextStyle(color: _copper),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: _copper),
              ),
            ),
            TextButton.icon(
              onPressed: _summarizeLink,
              icon: const Icon(Icons.link, size: 18, color: _muted),
              label: const Text(
                'Summarize a link',
                style: TextStyle(color: _parchment),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          _token == null
              ? 'To start jobs from here, tap the key icon above and add a token first.'
              : 'Starts the cloud job. Watch it on the Console tab.',
          style: const TextStyle(fontSize: 12.5, height: 1.4, color: _muted),
        ),
      ],
    );
  }
}
