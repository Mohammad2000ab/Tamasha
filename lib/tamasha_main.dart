import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:url_launcher/url_launcher.dart';

late Database db;
String apiKey = '';
final tick = ValueNotifier<int>(0);
const gold = Color(0xFFFFD60A);
const bg = Color(0xFF111114);
const surf = Color(0xFF1F1F25);
const imgBase = 'https://image.tmdb.org/t/p/';
typedef Rec = Map<String, Object?>;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  db = await openDatabase(
    p.join(await getDatabasesPath(), 'tamasha.db'),
    version: 1,
    onCreate: (d, v) async {
      await d.execute('CREATE TABLE kv(k TEXT PRIMARY KEY, v TEXT)');
      await d.execute(
          'CREATE TABLE shows(id INTEGER PRIMARY KEY, name TEXT, poster TEXT, backdrop TEXT, overview TEXT, status TEXT, added INTEGER, fav INTEGER DEFAULT 0)');
      await d.execute(
          'CREATE TABLE eps(show INTEGER, season INTEGER, ep INTEGER, name TEXT, air TEXT, runtime INTEGER, watched INTEGER DEFAULT 0, PRIMARY KEY(show, season, ep))');
      await d.execute(
          'CREATE TABLE movies(id INTEGER PRIMARY KEY, title TEXT, poster TEXT, backdrop TEXT, rel TEXT, runtime INTEGER, added INTEGER, watched INTEGER DEFAULT 0, watchlist INTEGER DEFAULT 0, fav INTEGER DEFAULT 0)');
    },
  );
  apiKey = await kvGet('key') ?? '';
  runApp(const App());
}

// ---------- helpers ----------
Future<String?> kvGet(String k) async {
  final r = await db.query('kv', where: 'k=?', whereArgs: [k]);
  return r.isEmpty ? null : r.first['v'] as String?;
}

Future<void> kvSet(String k, String v) async {
  await db.insert('kv', {'k': k, 'v': v}, conflictAlgorithm: ConflictAlgorithm.replace);
}

String fa(Object? s) => (s ?? '')
    .toString()
    .replaceAllMapped(RegExp(r'[0-9]'), (m) => '۰۱۲۳۴۵۶۷۸۹'[int.parse(m[0]!)]);

String titleOf(Map m) => (m['name'] ?? m['title'] ?? '').toString();

Future<Map<String, dynamic>> tmdb(String path, [Map<String, String> q = const {}]) async {
  final params = <String, String>{'language': 'fa-IR', ...q};
  final bearer = apiKey.length > 40;
  if (!bearer) params['api_key'] = apiKey;
  final uri = Uri.https('api.themoviedb.org', '/3$path', params);
  final r = await http
      .get(uri, headers: bearer ? {'Authorization': 'Bearer $apiKey'} : <String, String>{})
      .timeout(const Duration(seconds: 25));
  if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
  return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
}

Future<List> list(String path, [Map<String, String> q = const {}]) async =>
    (await tmdb(path, q))['results'] as List;

Widget poster(String? path, {double w = 90, double h = 135, String size = 'w342'}) => ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: (path == null || path.isEmpty)
          ? Container(width: w, height: h, color: surf, child: const Icon(Icons.movie_outlined, color: Colors.white24))
          : Image.network('$imgBase$size$path',
              width: w,
              height: h,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(width: w, height: h, color: surf)),
    );

void openItem(BuildContext c, Map m, String def) {
  final t = (m['media_type'] ?? def).toString();
  if (t == 'person') return;
  final id = m['id'] as int;
  Navigator.push(c, MaterialPageRoute(builder: (_) => t == 'movie' ? MovieDetail(id) : ShowDetail(id)));
}

void trailer(BuildContext c, Map d) {
  final vs = ((d['videos'] as Map?)?['results'] as List?) ?? [];
  final yt = vs.where((x) => x['site'] == 'YouTube').toList();
  dynamic pick;
  for (final x in yt) {
    if (x['type'] == 'Trailer') {
      pick = x;
      break;
    }
  }
  pick ??= yt.isEmpty ? null : yt.first;
  if (pick == null) {
    ScaffoldMessenger.of(c).showSnackBar(const SnackBar(content: Text('تریلری پیدا نشد')));
    return;
  }
  launchUrl(Uri.parse('https://www.youtube.com/watch?v=${pick['key']}'), mode: LaunchMode.externalApplication);
}

Future<void> addShow(int id, Map d) async {
  await db.insert(
      'shows',
      {
        'id': id,
        'name': d['name'],
        'poster': d['poster_path'],
        'backdrop': d['backdrop_path'],
        'overview': d['overview'],
        'status': d['status'],
        'added': DateTime.now().millisecondsSinceEpoch,
        'fav': 0,
      },
      conflictAlgorithm: ConflictAlgorithm.ignore);
  await syncEps(id, d);
}

Future<void> syncEps(int id, Map d) async {
  for (final s in (d['seasons'] as List? ?? [])) {
    final n = s['season_number'] as int;
    if (n == 0) continue;
    final sd = await tmdb('/tv/$id/season/$n');
    final b = db.batch();
    for (final e in (sd['episodes'] as List)) {
      b.insert(
          'eps',
          {
            'show': id,
            'season': n,
            'ep': e['episode_number'],
            'name': e['name'],
            'air': e['air_date'],
            'runtime': e['runtime'],
            'watched': 0
          },
          conflictAlgorithm: ConflictAlgorithm.ignore);
      b.update('eps', {'name': e['name'], 'air': e['air_date'], 'runtime': e['runtime']},
          where: 'show=? AND season=? AND ep=?', whereArgs: [id, n, e['episode_number']]);
    }
    await b.commit(noResult: true);
  }
}

Future<void> setEp(int show, int s, int e, bool w) async {
  await db.update('eps', {'watched': w ? 1 : 0},
      where: 'show=? AND season=? AND ep=?', whereArgs: [show, s, e]);
  tick.value++;
}

Future<void> setMovie(Map d, String field, int val) async {
  final id = d['id'] as int;
  await db.insert(
      'movies',
      {
        'id': id,
        'title': d['title'],
        'poster': d['poster_path'],
        'backdrop': d['backdrop_path'],
        'rel': d['release_date'],
        'runtime': d['runtime'],
        'added': DateTime.now().millisecondsSinceEpoch,
        'watched': 0,
        'watchlist': 0,
        'fav': 0,
      },
      conflictAlgorithm: ConflictAlgorithm.ignore);
  await db.update('movies', {field: val}, where: 'id=?', whereArgs: [id]);
  tick.value++;
}

const nextSql = '''
SELECT s.id, s.name, s.poster, e.season, e.ep, e.name AS en, e.air,
 (SELECT COUNT(*) FROM eps x WHERE x.show=s.id AND x.watched=1) AS w,
 (SELECT COUNT(*) FROM eps x WHERE x.show=s.id AND x.air>'' AND x.air<=date('now')) AS tot
FROM shows s JOIN eps e ON e.show=s.id AND e.watched=0 AND e.air>'' AND e.air<=date('now')
WHERE e.season*1000+e.ep = (SELECT MIN(y.season*1000+y.ep) FROM eps y WHERE y.show=s.id AND y.watched=0 AND y.air>'' AND y.air<=date('now'))
ORDER BY s.added DESC''';

const soonSql = '''
SELECT s.id, s.name, s.poster, e.season, e.ep, e.name AS en, e.air
FROM shows s JOIN eps e ON e.show=s.id AND e.watched=0 AND e.air>date('now')
WHERE e.season*1000+e.ep = (SELECT MIN(y.season*1000+y.ep) FROM eps y WHERE y.show=s.id AND y.watched=0 AND y.air>date('now'))
ORDER BY e.air''';

const allSql = '''
SELECT s.id, s.name, s.poster,
 (SELECT COUNT(*) FROM eps x WHERE x.show=s.id AND x.watched=1) AS w,
 (SELECT COUNT(*) FROM eps x WHERE x.show=s.id AND x.air>'' AND x.air<=date('now')) AS tot
FROM shows s ORDER BY s.added DESC''';

// ---------- app ----------
class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'تماشا',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          fontFamily: 'Vazir',
          colorScheme: const ColorScheme.dark(primary: gold, surface: surf),
          scaffoldBackgroundColor: bg,
          appBarTheme: const AppBarTheme(backgroundColor: bg, elevation: 0, scrolledUnderElevation: 0),
          navigationBarTheme: const NavigationBarThemeData(backgroundColor: surf, indicatorColor: Color(0x33FFD60A)),
        ),
        builder: (c, w) => Directionality(textDirection: TextDirection.rtl, child: w!),
        home: const Root(),
      );
}

class Root extends StatefulWidget {
  const Root({super.key});
  @override
  State<Root> createState() => _RootState();
}

class _RootState extends State<Root> {
  @override
  Widget build(BuildContext context) =>
      apiKey.isEmpty ? Setup(onDone: () => setState(() {})) : const Shell();
}

class Setup extends StatefulWidget {
  final VoidCallback onDone;
  const Setup({super.key, required this.onDone});
  @override
  State<Setup> createState() => _SetupState();
}

class _SetupState extends State<Setup> {
  final c = TextEditingController();
  String err = '';
  bool busy = false;

  Future<void> save() async {
    final k = c.text.trim();
    if (k.isEmpty) return;
    setState(() {
      busy = true;
      err = '';
    });
    apiKey = k;
    try {
      await tmdb('/configuration');
      await kvSet('key', k);
      widget.onDone();
    } catch (_) {
      apiKey = '';
      if (mounted) setState(() => err = 'کلید درست نیست یا اینترنت وصل نیست');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(24), children: [
            const SizedBox(height: 30),
            const Icon(Icons.live_tv, size: 72, color: gold),
            const SizedBox(height: 12),
            const Center(child: Text('به تماشا خوش آمدی', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800))),
            const SizedBox(height: 24),
            const Text(
                'برای دریافت اطلاعات فیلم و سریال به یک کلید رایگان TMDB نیاز داریم:\n\n'
                '۱) در سایت themoviedb.org ثبت‌نام کن\n'
                '۲) از Settings وارد بخش API شو و کلید بگیر (نوع Developer)\n'
                '۳) مقدار «API Key» یا «API Read Access Token» را اینجا بچسبان',
                style: TextStyle(height: 1.9, color: Colors.white70)),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => launchUrl(Uri.parse('https://www.themoviedb.org/settings/api'), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.open_in_new),
              label: const Text('باز کردن صفحهٔ کلید TMDB'),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: c,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'کلید API', border: OutlineInputBorder()),
            ),
            if (err.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(err, style: const TextStyle(color: Colors.redAccent))),
            const SizedBox(height: 16),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: gold, foregroundColor: Colors.black, minimumSize: const Size(0, 50)),
              onPressed: busy ? null : save,
              child: busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('ذخیره و شروع', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      );
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int i = 0;
  @override
  Widget build(BuildContext context) => Scaffold(
        body: IndexedStack(index: i, children: const [ShowsPage(), DiscoverPage(), MoviesPage(), ProfilePage()]),
        bottomNavigationBar: NavigationBar(
          selectedIndex: i,
          onDestinationSelected: (x) => setState(() => i = x),
          destinations: const [
            NavigationDestination(icon: Icon(Icons.tv_outlined), selectedIcon: Icon(Icons.tv, color: gold), label: 'سریال‌ها'),
            NavigationDestination(icon: Icon(Icons.explore_outlined), selectedIcon: Icon(Icons.explore, color: gold), label: 'کشف'),
            NavigationDestination(icon: Icon(Icons.movie_outlined), selectedIcon: Icon(Icons.movie, color: gold), label: 'فیلم‌ها'),
            NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person, color: gold), label: 'پروفایل'),
          ],
        ),
      );
}

// ---------- shows ----------
class ShowsPage extends StatefulWidget {
  const ShowsPage({super.key});
  @override
  State<ShowsPage> createState() => _ShowsPageState();
}

class _ShowsPageState extends State<ShowsPage> {
  List<Rec> next = [], soon = [], all = [];
  bool busy = false;

  @override
  void initState() {
    super.initState();
    tick.addListener(load);
    load();
  }

  @override
  void dispose() {
    tick.removeListener(load);
    super.dispose();
  }

  Future<void> load() async {
    final n = await db.rawQuery(nextSql);
    final s = await db.rawQuery(soonSql);
    final a = await db.rawQuery(allSql);
    if (mounted) {
      setState(() {
        next = n;
        soon = s;
        all = a;
      });
    }
  }

  Future<void> refresh() async {
    setState(() => busy = true);
    try {
      final ids = await db.query('shows', columns: ['id'], where: "status IS NOT 'Ended' AND status IS NOT 'Canceled'");
      for (final r in ids) {
        final id = r['id'] as int;
        await syncEps(id, await tmdb('/tv/$id'));
      }
    } catch (_) {}
    if (mounted) setState(() => busy = false);
    tick.value++;
  }

  Widget empty() => const Center(
      child: Padding(
          padding: EdgeInsets.all(32),
          child: Text('هنوز سریالی اضافه نکرده‌ای.\nاز بخش «کشف» شروع کن و سریال‌های موردعلاقه‌ات را دنبال کن.',
              textAlign: TextAlign.center, style: TextStyle(color: Colors.white54, height: 1.8))));

  Widget nextCard(Rec r) {
    final w = r['w'] as int, tot = r['tot'] as int;
    return InkWell(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ShowDetail(r['id'] as int))),
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: surf, borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          poster(r['poster'] as String?, w: 70, h: 105),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${r['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              const SizedBox(height: 4),
              Text('فصل ${fa(r['season'])} | قسمت ${fa(r['ep'])}', style: const TextStyle(color: gold, fontWeight: FontWeight.w700)),
              if (r['en'] != null && '${r['en']}'.isNotEmpty)
                Text('${r['en']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white54, fontSize: 12)),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: tot == 0 ? 0 : w / tot, color: gold, backgroundColor: Colors.white12, minHeight: 4),
              const SizedBox(height: 4),
              Text('${fa(w)} از ${fa(tot)} قسمت', style: const TextStyle(color: Colors.white38, fontSize: 11)),
            ]),
          ),
          IconButton(
            iconSize: 38,
            color: gold,
            icon: const Icon(Icons.check_circle_outline),
            onPressed: () => setEp(r['id'] as int, r['season'] as int, r['ep'] as int, true),
          ),
        ]),
      ),
    );
  }

  Widget soonCard(Rec r) {
    final dt = DateTime.tryParse('${r['air']}');
    final days = dt == null ? null : dt.difference(DateTime.now()).inDays + 1;
    return InkWell(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ShowDetail(r['id'] as int))),
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: surf, borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          poster(r['poster'] as String?, w: 60, h: 90),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${r['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text('فصل ${fa(r['season'])} | قسمت ${fa(r['ep'])}', style: const TextStyle(color: Colors.white70)),
              Text(fa(r['air']), style: const TextStyle(color: Colors.white38, fontSize: 12)),
            ]),
          ),
          if (days != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(color: const Color(0x33FFD60A), borderRadius: BorderRadius.circular(10)),
              child: Column(children: [
                Text(fa(days), style: const TextStyle(color: gold, fontWeight: FontWeight.w800, fontSize: 18)),
                const Text('روز', style: TextStyle(color: gold, fontSize: 11)),
              ]),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 3,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('تماشا', style: TextStyle(color: gold, fontWeight: FontWeight.w800, fontSize: 22)),
            actions: [
              busy
                  ? const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)))
                  : IconButton(icon: const Icon(Icons.refresh), tooltip: 'به‌روزرسانی قسمت‌ها', onPressed: refresh),
            ],
            bottom: const TabBar(indicatorColor: gold, labelColor: gold, tabs: [Tab(text: 'بعدی برای دیدن'), Tab(text: 'پیش‌رو'), Tab(text: 'همه')]),
          ),
          body: TabBarView(children: [
            next.isEmpty ? (all.isEmpty ? empty() : const Center(child: Text('همه‌چیز را دیده‌ای 🎉', style: TextStyle(color: Colors.white54)))) : ListView(padding: const EdgeInsets.only(top: 12, bottom: 20), children: [for (final r in next) nextCard(r)]),
            soon.isEmpty ? const Center(child: Text('قسمت جدیدی در راه نیست', style: TextStyle(color: Colors.white54))) : ListView(padding: const EdgeInsets.only(top: 12, bottom: 20), children: [for (final r in soon) soonCard(r)]),
            all.isEmpty
                ? empty()
                : GridView.builder(
                    padding: const EdgeInsets.all(12),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, childAspectRatio: .52, crossAxisSpacing: 10, mainAxisSpacing: 10),
                    itemCount: all.length,
                    itemBuilder: (_, i) {
                      final r = all[i];
                      final w = r['w'] as int, tot = r['tot'] as int;
                      return GestureDetector(
                        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ShowDetail(r['id'] as int))),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(child: poster(r['poster'] as String?, w: double.infinity, h: double.infinity)),
                          const SizedBox(height: 4),
                          LinearProgressIndicator(value: tot == 0 ? 0 : w / tot, color: gold, backgroundColor: Colors.white12, minHeight: 3),
                          const SizedBox(height: 4),
                          Text('${r['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
                        ]),
                      );
                    }),
          ]),
        ),
      );
}

// ---------- discover ----------
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key});
  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  final sc = TextEditingController();
  List? res;
  bool loading = false;
  String err = '';
  late final Future<List> f1 = list('/trending/all/week');
  late final Future<List> f2 = list('/tv/popular');
  late final Future<List> f3 = list('/movie/popular');
  late final Future<List> f4 = list('/tv/top_rated');

  Future<void> search(String q) async {
    q = q.trim();
    if (q.isEmpty) {
      setState(() => res = null);
      return;
    }
    setState(() {
      loading = true;
      err = '';
    });
    try {
      final r = await list('/search/multi', {'query': q});
      res = r.where((m) => m['media_type'] != 'person').toList();
    } catch (_) {
      err = 'جستجو انجام نشد. اینترنت را بررسی کن';
    }
    if (mounted) setState(() => loading = false);
  }

  Widget section(String title, Future<List> f, String def) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 18, 16, 8), child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
        SizedBox(
          height: 200,
          child: FutureBuilder<List>(
            future: f,
            builder: (_, s) {
              if (s.hasError) return const Center(child: Text('اینترنت یا کلید API را بررسی کن', style: TextStyle(color: Colors.white54)));
              if (!s.hasData) return const Center(child: CircularProgressIndicator());
              final l = s.data!.where((m) => m['media_type'] != 'person').toList();
              return ListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: l.length,
                itemBuilder: (_, i) {
                  final m = l[i] as Map;
                  return GestureDetector(
                    onTap: () => openItem(context, m, def),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: SizedBox(
                        width: 108,
                        child: Column(children: [
                          poster(m['poster_path'] as String?, w: 108, h: 160),
                          const SizedBox(height: 4),
                          Text(titleOf(m), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
                        ]),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ]);

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: TextField(
            controller: sc,
            onSubmitted: search,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'جستجوی فیلم و سریال...',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: res == null ? null : IconButton(icon: const Icon(Icons.close), onPressed: () { sc.clear(); setState(() => res = null); }),
              filled: true,
              fillColor: surf,
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
            ),
          ),
        ),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : res != null
                ? (res!.isEmpty
                    ? Center(child: Text(err.isEmpty ? 'نتیجه‌ای پیدا نشد' : err, style: const TextStyle(color: Colors.white54)))
                    : ListView.builder(
                        itemCount: res!.length,
                        itemBuilder: (_, i) {
                          final m = res![i] as Map;
                          final yr = '${m['first_air_date'] ?? m['release_date'] ?? ''}';
                          return ListTile(
                            onTap: () => openItem(context, m, 'tv'),
                            leading: poster(m['poster_path'] as String?, w: 46, h: 69, size: 'w185'),
                            title: Text(titleOf(m)),
                            subtitle: Text('${m['media_type'] == 'movie' ? 'فیلم' : 'سریال'}${yr.length >= 4 ? ' • ${fa(yr.substring(0, 4))}' : ''}'),
                          );
                        }))
                : ListView(children: [
                    section('پرطرفدار این هفته', f1, 'tv'),
                    section('سریال‌های محبوب', f2, 'tv'),
                    section('فیلم‌های محبوب', f3, 'movie'),
                    section('بهترین سریال‌ها', f4, 'tv'),
                    const SizedBox(height: 20),
                  ]),
      );
}

// ---------- show detail ----------
class ShowDetail extends StatefulWidget {
  final int id;
  const ShowDetail(this.id, {super.key});
  @override
  State<ShowDetail> createState() => _ShowDetailState();
}

class _ShowDetailState extends State<ShowDetail> {
  Map<String, dynamic>? d;
  String err = '';
  bool added = false, fav = false, busy = false;
  List<Rec> eps = [];

  @override
  void initState() {
    super.initState();
    tick.addListener(local);
    init();
  }

  @override
  void dispose() {
    tick.removeListener(local);
    super.dispose();
  }

  Future<void> init() async {
    try {
      final x = await tmdb('/tv/${widget.id}', {'append_to_response': 'videos', 'include_video_language': 'fa,en,null'});
      if ('${x['overview'] ?? ''}'.isEmpty) {
        try {
          final e = await tmdb('/tv/${widget.id}', {'language': 'en-US'});
          x['overview'] = e['overview'];
        } catch (_) {}
      }
      if (mounted) setState(() => d = x);
    } catch (_) {
      if (mounted) setState(() => err = 'دریافت اطلاعات ممکن نشد. اینترنت را بررسی کن');
    }
    await local();
  }

  Future<void> local() async {
    final s = await db.query('shows', where: 'id=?', whereArgs: [widget.id]);
    final e = await db.query('eps', where: 'show=?', whereArgs: [widget.id], orderBy: 'season, ep');
    if (mounted) {
      setState(() {
        added = s.isNotEmpty;
        fav = s.isNotEmpty && s.first['fav'] == 1;
        eps = e;
      });
    }
  }

  Future<void> toggleAdd() async {
    if (added) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('دنبال کردن این سریال لغو شود؟'),
          content: const Text('پیشرفت قسمت‌های دیده‌شده هم پاک می‌شود.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('خیر')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('بله')),
          ],
        ),
      );
      if (ok == true) {
        await db.delete('eps', where: 'show=?', whereArgs: [widget.id]);
        await db.delete('shows', where: 'id=?', whereArgs: [widget.id]);
        tick.value++;
      }
      return;
    }
    setState(() => busy = true);
    try {
      await addShow(widget.id, d!);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('افزودن انجام نشد. دوباره تلاش کن')));
    }
    if (mounted) setState(() => busy = false);
    tick.value++;
  }

  Future<void> markSeason(int n, bool on) async {
    await db.update('eps', {'watched': on ? 1 : 0},
        where: "show=? AND season=? AND air>'' AND air<=date('now')", whereArgs: [widget.id, n]);
    tick.value++;
  }

  Widget seasonTile(int n, List<Rec> list, String today) {
    bool aired(Rec e) {
      final a = '${e['air'] ?? ''}';
      return a.isNotEmpty && a.compareTo(today) <= 0;
    }

    final w = list.where((e) => e['watched'] == 1).length;
    final airedN = list.where(aired).length;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(color: surf, borderRadius: BorderRadius.circular(12)),
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        title: Text('فصل ${fa(n)}', style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text('${fa(w)} از ${fa(list.length)} قسمت', style: const TextStyle(color: Colors.white54, fontSize: 12)),
        children: [
          ListTile(
            dense: true,
            leading: Icon(w >= airedN && airedN > 0 ? Icons.remove_done : Icons.done_all, color: gold),
            title: Text(w >= airedN && airedN > 0 ? 'برداشتن علامت همه' : 'علامت‌گذاری همه به‌عنوان دیده‌شده'),
            onTap: () => markSeason(n, !(w >= airedN && airedN > 0)),
          ),
          for (final e in list)
            CheckboxListTile(
              activeColor: gold,
              checkColor: Colors.black,
              value: e['watched'] == 1,
              onChanged: aired(e) ? (x) => setEp(widget.id, n, e['ep'] as int, x ?? false) : null,
              title: Text('قسمت ${fa(e['ep'])}${(e['name'] ?? '').toString().isEmpty ? '' : ' — ${e['name']}'}', style: TextStyle(color: aired(e) ? Colors.white : Colors.white38)),
              subtitle: Text(('${e['air'] ?? ''}').isEmpty ? 'تاریخ نامشخص' : fa(e['air']), style: const TextStyle(fontSize: 12, color: Colors.white38)),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final x = d;
    if (x == null) {
      return Scaffold(appBar: AppBar(), body: Center(child: err.isEmpty ? const CircularProgressIndicator() : Text(err, style: const TextStyle(color: Colors.white54))));
    }
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final seasons = <int, List<Rec>>{};
    for (final e in eps) {
      seasons.putIfAbsent(e['season'] as int, () => []).add(e);
    }
    final aired = eps.where((e) => '${e['air'] ?? ''}'.isNotEmpty && '${e['air']}'.compareTo(today) <= 0).length;
    final seen = eps.where((e) => e['watched'] == 1).length;
    final genres = ((x['genres'] as List?) ?? []).map((g) => g['name']).join('، ');
    final rate = x['vote_average'] as num?;
    final yr = '${x['first_air_date'] ?? ''}';
    final stat = {'Returning Series': 'در حال پخش', 'Ended': 'پایان‌یافته', 'Canceled': 'لغو شده', 'In Production': 'در حال تولید'}[x['status']] ?? '${x['status'] ?? ''}';
    return Scaffold(
      body: ListView(padding: EdgeInsets.zero, children: [
        Stack(children: [
          (x['backdrop_path'] ?? x['poster_path']) == null
              ? Container(height: 240, color: surf)
              : Image.network('${imgBase}w780${x['backdrop_path'] ?? x['poster_path']}', height: 240, width: double.infinity, fit: BoxFit.cover, errorBuilder: (_, __, ___) => Container(height: 240, color: surf)),
          Container(height: 240, decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x66000000), bg]))),
          SafeArea(child: Padding(padding: const EdgeInsets.all(6), child: IconButton(style: IconButton.styleFrom(backgroundColor: Colors.black54), icon: const Icon(Icons.arrow_forward), onPressed: () => Navigator.pop(context)))),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${x['name']}', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Wrap(spacing: 10, children: [
              if (yr.length >= 4) Text(fa(yr.substring(0, 4)), style: const TextStyle(color: Colors.white60)),
              Text(stat, style: const TextStyle(color: gold)),
              Text('${fa(x['number_of_seasons'])} فصل', style: const TextStyle(color: Colors.white60)),
              if (rate != null && rate > 0) Text('⭐ ${fa(rate.toStringAsFixed(1).replaceAll('.', '٫'))}', style: const TextStyle(color: Colors.white60)),
            ]),
            if (genres.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(genres, style: const TextStyle(color: Colors.white54, fontSize: 12))),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: added ? surf : gold, foregroundColor: added ? gold : Colors.black, minimumSize: const Size(0, 48)),
                  onPressed: busy ? null : toggleAdd,
                  icon: busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(added ? Icons.check : Icons.add),
                  label: Text(added ? 'در حال دنبال کردن' : 'دنبال کردن', style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(icon: const Icon(Icons.play_circle_outline), onPressed: () => trailer(context, x)),
              if (added)
                IconButton.filledTonal(
                  icon: Icon(fav ? Icons.favorite : Icons.favorite_border, color: fav ? Colors.redAccent : null),
                  onPressed: () async {
                    await db.update('shows', {'fav': fav ? 0 : 1}, where: 'id=?', whereArgs: [widget.id]);
                    tick.value++;
                  },
                ),
            ]),
            const SizedBox(height: 16),
            if ('${x['overview'] ?? ''}'.isNotEmpty) Text('${x['overview']}', style: const TextStyle(height: 1.9, color: Colors.white70)),
            if (added && eps.isNotEmpty) ...[
              const SizedBox(height: 18),
              Row(children: [
                const Text('پیشرفت', style: TextStyle(fontWeight: FontWeight.w800)),
                const Spacer(),
                Text('${fa(seen)} از ${fa(aired)} قسمت', style: const TextStyle(color: Colors.white54, fontSize: 12)),
              ]),
              const SizedBox(height: 6),
              LinearProgressIndicator(value: aired == 0 ? 0 : (seen / aired).clamp(0, 1).toDouble(), color: gold, backgroundColor: Colors.white12, minHeight: 6),
              const SizedBox(height: 16),
              for (final en in seasons.entries) seasonTile(en.key, en.value, today),
            ] else if (!added)
              const Padding(padding: EdgeInsets.only(top: 18), child: Text('برای علامت‌گذاری قسمت‌ها، سریال را دنبال کن.', style: TextStyle(color: Colors.white38))),
          ]),
        ),
      ]),
    );
  }
}

// ---------- movie detail ----------
class MovieDetail extends StatefulWidget {
  final int id;
  const MovieDetail(this.id, {super.key});
  @override
  State<MovieDetail> createState() => _MovieDetailState();
}

class _MovieDetailState extends State<MovieDetail> {
  Map<String, dynamic>? d;
  String err = '';
  Rec? row;

  @override
  void initState() {
    super.initState();
    tick.addListener(local);
    init();
  }

  @override
  void dispose() {
    tick.removeListener(local);
    super.dispose();
  }

  Future<void> init() async {
    try {
      final x = await tmdb('/movie/${widget.id}', {'append_to_response': 'videos', 'include_video_language': 'fa,en,null'});
      if ('${x['overview'] ?? ''}'.isEmpty) {
        try {
          final e = await tmdb('/movie/${widget.id}', {'language': 'en-US'});
          x['overview'] = e['overview'];
        } catch (_) {}
      }
      if (mounted) setState(() => d = x);
    } catch (_) {
      if (mounted) setState(() => err = 'دریافت اطلاعات ممکن نشد. اینترنت را بررسی کن');
    }
    await local();
  }

  Future<void> local() async {
    final r = await db.query('movies', where: 'id=?', whereArgs: [widget.id]);
    if (mounted) setState(() => row = r.isEmpty ? null : r.first);
  }

  @override
  Widget build(BuildContext context) {
    final x = d;
    if (x == null) {
      return Scaffold(appBar: AppBar(), body: Center(child: err.isEmpty ? const CircularProgressIndicator() : Text(err, style: const TextStyle(color: Colors.white54))));
    }
    bool on(String k) => row != null && row![k] == 1;
    final genres = ((x['genres'] as List?) ?? []).map((g) => g['name']).join('، ');
    final rate = x['vote_average'] as num?;
    final yr = '${x['release_date'] ?? ''}';
    final rt = x['runtime'] as int?;
    Widget act(IconData i, IconData ia, String t, String k) => Expanded(
          child: InkWell(
            onTap: () => setMovie(x, k, on(k) ? 0 : 1),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(color: on(k) ? const Color(0x33FFD60A) : surf, borderRadius: BorderRadius.circular(12)),
              child: Column(children: [Icon(on(k) ? ia : i, color: on(k) ? gold : Colors.white70), const SizedBox(height: 4), Text(t, style: TextStyle(fontSize: 12, color: on(k) ? gold : Colors.white70))]),
            ),
          ),
        );
    return Scaffold(
      body: ListView(padding: EdgeInsets.zero, children: [
        Stack(children: [
          (x['backdrop_path'] ?? x['poster_path']) == null
              ? Container(height: 240, color: surf)
              : Image.network('${imgBase}w780${x['backdrop_path'] ?? x['poster_path']}', height: 240, width: double.infinity, fit: BoxFit.cover, errorBuilder: (_, __, ___) => Container(height: 240, color: surf)),
          Container(height: 240, decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x66000000), bg]))),
          SafeArea(child: Padding(padding: const EdgeInsets.all(6), child: IconButton(style: IconButton.styleFrom(backgroundColor: Colors.black54), icon: const Icon(Icons.arrow_forward), onPressed: () => Navigator.pop(context)))),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${x['title']}', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Wrap(spacing: 10, children: [
              if (yr.length >= 4) Text(fa(yr.substring(0, 4)), style: const TextStyle(color: Colors.white60)),
              if (rt != null && rt > 0) Text('${fa(rt)} دقیقه', style: const TextStyle(color: Colors.white60)),
              if (rate != null && rate > 0) Text('⭐ ${fa(rate.toStringAsFixed(1).replaceAll('.', '٫'))}', style: const TextStyle(color: Colors.white60)),
            ]),
            if (genres.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(genres, style: const TextStyle(color: Colors.white54, fontSize: 12))),
            const SizedBox(height: 14),
            Row(children: [
              act(Icons.check_circle_outline, Icons.check_circle, 'دیدم', 'watched'),
              const SizedBox(width: 8),
              act(Icons.bookmark_border, Icons.bookmark, 'لیست تماشا', 'watchlist'),
              const SizedBox(width: 8),
              act(Icons.favorite_border, Icons.favorite, 'علاقه‌مندی', 'fav'),
            ]),
            const SizedBox(height: 10),
            OutlinedButton.icon(onPressed: () => trailer(context, x), icon: const Icon(Icons.play_circle_outline), label: const Text('تماشای تریلر'), style: OutlinedButton.styleFrom(minimumSize: const Size(double.infinity, 46))),
            const SizedBox(height: 16),
            if ('${x['overview'] ?? ''}'.isNotEmpty) Text('${x['overview']}', style: const TextStyle(height: 1.9, color: Colors.white70)),
          ]),
        ),
      ]),
    );
  }
}

// ---------- movies ----------
class MoviesPage extends StatefulWidget {
  const MoviesPage({super.key});
  @override
  State<MoviesPage> createState() => _MoviesPageState();
}

class _MoviesPageState extends State<MoviesPage> {
  final data = <String, List<Rec>>{'watchlist': [], 'watched': [], 'fav': []};

  @override
  void initState() {
    super.initState();
    tick.addListener(load);
    load();
  }

  @override
  void dispose() {
    tick.removeListener(load);
    super.dispose();
  }

  Future<void> load() async {
    for (final k in data.keys.toList()) {
      data[k] = await db.query('movies', where: '$k=1', orderBy: 'added DESC');
    }
    if (mounted) setState(() {});
  }

  Widget grid(String k) {
    final l = data[k]!;
    if (l.isEmpty) return const Center(child: Text('اینجا هنوز چیزی نیست', style: TextStyle(color: Colors.white54)));
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, childAspectRatio: .55, crossAxisSpacing: 10, mainAxisSpacing: 10),
      itemCount: l.length,
      itemBuilder: (_, i) => GestureDetector(
        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => MovieDetail(l[i]['id'] as int))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: poster(l[i]['poster'] as String?, w: double.infinity, h: double.infinity)),
          const SizedBox(height: 4),
          Text('${l[i]['title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 3,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('فیلم‌ها', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20)),
            bottom: const TabBar(indicatorColor: gold, labelColor: gold, tabs: [Tab(text: 'لیست تماشا'), Tab(text: 'دیده‌شده'), Tab(text: 'علاقه‌مندی')]),
          ),
          body: TabBarView(children: [grid('watchlist'), grid('watched'), grid('fav')]),
        ),
      );
}

// ---------- profile ----------
class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});
  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  int mins = 0, shows = 0, eps = 0, movies = 0;

  @override
  void initState() {
    super.initState();
    tick.addListener(load);
    load();
  }

  @override
  void dispose() {
    tick.removeListener(load);
    super.dispose();
  }

  Future<int> one(String sql) async => Sqflite.firstIntValue(await db.rawQuery(sql)) ?? 0;

  Future<void> load() async {
    final a = await one('SELECT COALESCE(SUM(COALESCE(runtime,40)),0) FROM eps WHERE watched=1');
    final b = await one('SELECT COALESCE(SUM(COALESCE(runtime,100)),0) FROM movies WHERE watched=1');
    final s = await one('SELECT COUNT(*) FROM shows');
    final e = await one('SELECT COUNT(*) FROM eps WHERE watched=1');
    final m = await one('SELECT COUNT(*) FROM movies WHERE watched=1');
    if (mounted) {
      setState(() {
        mins = a + b;
        shows = s;
        eps = e;
        movies = m;
      });
    }
  }

  Widget box(String n, String l) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16),
          decoration: BoxDecoration(color: surf, borderRadius: BorderRadius.circular(14)),
          child: Column(children: [
            Text(n, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: gold)),
            Text(l, style: const TextStyle(color: Colors.white60, fontSize: 12)),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final days = mins ~/ 1440;
    final months = days ~/ 30;
    final hours = (mins % 1440) ~/ 60;
    return Scaffold(
      appBar: AppBar(title: const Text('پروفایل', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        const Text('زمان تماشا', style: TextStyle(fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        Row(children: [box(fa(months), 'ماه'), const SizedBox(width: 10), box(fa(days % 30), 'روز'), const SizedBox(width: 10), box(fa(hours), 'ساعت')]),
        const SizedBox(height: 16),
        Row(children: [box(fa(shows), 'سریال'), const SizedBox(width: 10), box(fa(eps), 'قسمت دیده‌شده'), const SizedBox(width: 10), box(fa(movies), 'فیلم دیده‌شده')]),
        const SizedBox(height: 24),
        Container(
          decoration: BoxDecoration(color: surf, borderRadius: BorderRadius.circular(14)),
          child: Column(children: [
            ListTile(
              leading: const Icon(Icons.key, color: gold),
              title: const Text('کلید TMDB'),
              subtitle: const Text('تغییر کلید API'),
              onTap: () async {
                final c = TextEditingController(text: apiKey);
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('کلید TMDB'),
                    content: TextField(controller: c, textDirection: TextDirection.ltr),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('لغو')),
                      TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('ذخیره')),
                    ],
                  ),
                );
                if (ok == true && c.text.trim().isNotEmpty) {
                  apiKey = c.text.trim();
                  await kvSet('key', apiKey);
                }
              },
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.info_outline, color: gold),
              title: const Text('درباره برنامه'),
              onTap: () => showDialog(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('تماشا'),
                  content: const Text('نسخه ۱٫۰\n\nسازنده: محمد عبدالهی\n\nاین برنامه از API سایت TMDB استفاده می‌کند ولی توسط TMDB تأیید یا پشتیبانی نشده است.'),
                  actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('بستن'))],
                ),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}
