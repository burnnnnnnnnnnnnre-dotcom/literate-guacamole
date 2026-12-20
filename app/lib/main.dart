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

// Palette: ink-black ground, parchment text, oxidized-copper accent.
const Color _ink = Color(0xFF0C0F12);
const Color _panel = Color(0xFF141A1F);
const Color _rule = Color(0xFF26313A);
const Color _parchment = Color(0xFFE9E4D6);
const Color _muted = Color(0xFF8E9A9C);
const Color _copper = Color(0xFF6FB7A5);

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
      home: const HomePage(),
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
