import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'edit_state.dart';
import 'models.dart';

Future<File> _file(String name) async =>
    File('${(await getApplicationDocumentsDirectory()).path}/$name');

// ---------- القوالب ----------
Future<List<DocTemplate>> loadTemplates() async {
  try {
    final f = await _file('templates.json');
    if (await f.exists()) {
      return (jsonDecode(await f.readAsString()) as List).map((e) => DocTemplate.fromJson(e)).toList();
    }
  } catch (_) {}
  return loadDefaultTemplates();
}

/// قاعدة قوالب المستمسكات: assets/templates.json
Future<List<DocTemplate>> loadDefaultTemplates() async {
  final s = await rootBundle.loadString('assets/templates.json');
  return (jsonDecode(s) as List).map((e) => DocTemplate.fromJson(e)).toList();
}

Future<void> saveTemplates(List<DocTemplate> t) async {
  final f = await _file('templates.json');
  await f.writeAsString(jsonEncode(t.map((e) => e.toJson()).toList()));
}

// ---------- المشاريع ----------
String projectToJson(Project p) => jsonEncode({
      'version': 1,
      'template': p.template.toJson(),
      'landscape': p.landscape,
      'margin': p.margin,
      'gap': p.gap,
      'items': p.items.map((e) => e.toJson()).toList(),
    });

Future<Project> projectFromJson(String s) async {
  final m = jsonDecode(s) as Map;
  final items = <PageItem>[];
  for (final e in (m['items'] as List)) {
    final orig = base64Decode(e['orig']);
    EditState? st;
    Uint8List bytes = orig;
    if (e['edit'] != null) {
      st = EditState.fromMap(e['edit']);
      bytes = await compute(processImage, {'bytes': orig, 'state': st.toMap()});
    }
    final d = await decodeImageFromList(bytes);
    items.add(PageItem(
      id: e['id'],
      bytes: bytes,
      original: orig,
      edit: st,
      aspect: d.width / d.height,
      x: (e['x'] as num).toDouble(),
      y: (e['y'] as num).toDouble(),
      w: (e['w'] as num).toDouble(),
      h: (e['h'] as num).toDouble(),
      pxW: d.width,
      pxH: d.height,
      rotation: (e['rot'] as num).toDouble(),
      lockAspect: e['lock'] == true,
      back: e['back'] == true,
    ));
  }
  return Project(DocTemplate.fromJson(m['template']), m['landscape'] == true,
      (m['margin'] as num).toDouble(), (m['gap'] as num).toDouble(), items);
}

// ---------- الحفظ التلقائي والاستعادة ----------
Future<void> autosave(Project p) async =>
    (await _file('autosave.mstmk')).writeAsString(projectToJson(p));

Future<Project?> loadAutosave() async {
  try {
    final f = await _file('autosave.mstmk');
    if (await f.exists()) return projectFromJson(await f.readAsString());
  } catch (_) {}
  return null;
}

Future<void> clearAutosave() async {
  final f = await _file('autosave.mstmk');
  if (await f.exists()) await f.delete();
}

// ---------- حفظ وفتح ملفات ----------
Future<bool> saveBytes(String name, Uint8List bytes, {List<String>? ext}) async {
  if (Platform.isAndroid || Platform.isIOS) {
    final p = await FilePicker.platform.saveFile(fileName: name, bytes: bytes, allowedExtensions: ext, type: ext == null ? FileType.any : FileType.custom);
    return p != null;
  }
  final p = await FilePicker.platform.saveFile(fileName: name, allowedExtensions: ext, type: ext == null ? FileType.any : FileType.custom);
  if (p == null) return false;
  await File(p).writeAsBytes(bytes);
  return true;
}

Future<Uint8List?> pickProjectFile() async {
  final r = await FilePicker.platform.pickFiles(withData: true);
  return r?.files.single.bytes;
}
