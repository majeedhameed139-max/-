import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'models.dart';
import 'storage.dart';
import 'workspace.dart';

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'المستمسكات',
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF0B6E4F)),
        home: const Home(),
      );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  List<DocTemplate> templates = [];
  bool loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    templates = await loadTemplates();
    setState(() => loading = false);
    final saved = await loadAutosave(); // استعادة بعد إغلاق مفاجئ
    if (saved != null && mounted) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('استعادة آخر مشروع'),
          content: const Text('وُجد مشروع لم يُحفظ بسبب إغلاق التطبيق. هل تريد استعادته؟'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('تجاهل')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('استعادة')),
          ],
        ),
      );
      if (ok == true && mounted) {
        _open(saved.template, saved);
      } else {
        await clearAutosave();
      }
    }
  }

  void _open(DocTemplate t, [Project? p]) => Navigator.push(
      context, MaterialPageRoute(builder: (_) => Workspace(template: t, initial: p)));

  Future<void> _openProject() async {
    final b = await pickProjectFile();
    if (b == null) return;
    try {
      final p = await projectFromJson(utf8.decode(b));
      if (mounted) _open(p.template, p);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('ملف المشروع غير صالح')));
      }
    }
  }

  Future<void> _editTemplate(DocTemplate t, {bool isNew = false}) async {
    final n = TextEditingController(text: t.name);
    final w = TextEditingController(text: t.w.toString());
    final h = TextEditingController(text: t.h.toString());
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(isNew ? 'قالب جديد' : 'تعديل القالب'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: n, decoration: const InputDecoration(labelText: 'الاسم')),
          TextField(controller: w, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'العرض (ملم)')),
          TextField(controller: h, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'الارتفاع (ملم)')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('حفظ')),
        ],
      ),
    );
    if (ok == true) {
      setState(() {
        t.name = n.text;
        t.w = double.tryParse(w.text) ?? t.w;
        t.h = double.tryParse(h.text) ?? t.h;
        if (isNew) templates.add(t);
      });
      await saveTemplates(templates);
    }
  }

  /// نسخ قالب إلى "قوالبي المحفوظة" مع إمكانية تعديل أبعاده.
  Future<void> _saveCopy(DocTemplate t) =>
      _editTemplate(DocTemplate('${t.name} (نسخة)', t.w, t.h, custom: true), isNew: true);

  Widget _tile(DocTemplate t) => Card(
        child: ListTile(
          leading: const Icon(Icons.badge_outlined),
          title: Text(t.name),
          subtitle: Text('${t.w} × ${t.h} ملم'),
          trailing: PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'edit') _editTemplate(t);
              if (v == 'copy') _saveCopy(t);
              if (v == 'del') {
                setState(() => templates.remove(t));
                await saveTemplates(templates);
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'edit', child: Text('تعديل الأبعاد')),
              const PopupMenuItem(value: 'copy', child: Text('حفظ نسخة في قوالبي')),
              const PopupMenuItem(value: 'del', child: Text('حذف')),
            ],
          ),
          onTap: () => _open(t),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final builtIn = templates.where((t) => !t.custom).toList();
    final mine = templates.where((t) => t.custom).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('المستمسكات العراقية'), actions: [
        IconButton(tooltip: 'فتح مشروع محفوظ', onPressed: _openProject, icon: const Icon(Icons.folder_open)),
        IconButton(
            tooltip: 'إعادة القوالب الافتراضية',
            onPressed: () async {
              templates = await loadDefaultTemplates();
              await saveTemplates(templates);
              setState(() {});
            },
            icon: const Icon(Icons.restore)),
      ]),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _editTemplate(DocTemplate('قالب جديد', 100, 70, custom: true), isNew: true),
        icon: const Icon(Icons.add),
        label: const Text('قالب جديد'),
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(12), children: [
              for (final t in builtIn) _tile(t),
              if (mine.isNotEmpty) ...[
                const Padding(
                    padding: EdgeInsets.fromLTRB(4, 16, 4, 6),
                    child: Text('قوالبي المحفوظة', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
                for (final t in mine) _tile(t),
              ],
              const SizedBox(height: 80),
            ]),
    );
  }
}
