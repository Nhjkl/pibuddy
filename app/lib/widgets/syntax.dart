import 'package:flutter/material.dart';
import 'package:re_highlight/re_highlight.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/styles/a11y-dark.dart';
import 'package:re_highlight/styles/a11y-light.dart';

// ---------------- 代码块语法高亮 ----------------
// re_highlight(纯 Dart 移植 highlight.js):按需注册常用语言,全局单例;
// 主题用 a11y-dark/a11y-light(无障碍对比度优先),只取前景色,
// 背景仍由代码块自己的 codeBg 提供,避免主题底色和气泡冲突。

final _hl = Highlight()
  ..registerLanguage('dart', langDart)
  ..registerLanguage('javascript', langJavascript)
  ..registerLanguage('js', langJavascript)
  ..registerLanguage('typescript', langTypescript)
  ..registerLanguage('ts', langTypescript)
  ..registerLanguage('python', langPython)
  ..registerLanguage('py', langPython)
  ..registerLanguage('json', langJson)
  ..registerLanguage('yaml', langYaml)
  ..registerLanguage('yml', langYaml)
  ..registerLanguage('bash', langBash)
  ..registerLanguage('sh', langBash)
  ..registerLanguage('shell', langBash)
  ..registerLanguage('sql', langSql)
  ..registerLanguage('xml', langXml)
  ..registerLanguage('html', langXml)
  ..registerLanguage('svg', langXml)
  ..registerLanguage('css', langCss)
  ..registerLanguage('java', langJava)
  ..registerLanguage('kotlin', langKotlin)
  ..registerLanguage('kt', langKotlin)
  ..registerLanguage('go', langGo)
  ..registerLanguage('rust', langRust)
  ..registerLanguage('rs', langRust)
  ..registerLanguage('markdown', langMarkdown)
  ..registerLanguage('md', langMarkdown);

/// 归一化语言名:常见别名 → highlight.js 键;不在注册表里的返回 null(不高亮)
String? _canonicalLang(String? lang) {
  if (lang == null || lang.isEmpty) return null;
  final l = lang.toLowerCase();
  const alias = {
    'c': 'java', // 没注册 C,借 java 的关键字近似(注释/字符串/数字都对)
    'cpp': 'java',
    'c++': 'java',
    'csharp': 'java',
    'cs': 'java',
    'c#': 'java',
    'scala': 'java',
    'groovy': 'java',
    'toml': 'yaml',
    'ini': 'yaml',
    'properties': 'yaml',
    'zsh': 'bash',
    'console': 'bash',
    'vue': 'xml',
    'jsx': 'javascript',
    'tsx': 'typescript',
    'http': 'json',
    'plaintext': null,
    'text': null,
    'txt': null,
  };
  return alias.containsKey(l) ? alias[l] : l;
}

/// 生成高亮 TextSpan;语言未注册/解析失败返回 null(调用方回退纯文本)
TextSpan? _highlightCodeSpan(
  String code,
  String? lang, {
  required TextStyle base,
  required bool dark,
}) {
  final key = _canonicalLang(lang);
  if (key == null) return null;
  // 主题只给颜色,叠加 base(等宽/字号/行高)保住排版;丢掉主题底色
  final src = dark ? a11YDarkTheme : a11YLightTheme;
  final theme = <String, TextStyle>{
    for (final e in src.entries)
      if (e.key != 'root') e.key: base.merge(e.value),
  };
  try {
    final result = _hl.highlight(code: code, language: key);
    final renderer = TextSpanRenderer(base, theme);
    result.render(renderer);
    return renderer.span;
  } catch (_) {
    // 高亮引擎对个别片段抛错:返回 null,调用方按纯文本渲染
    return null;
  }
}

/// codeSpan 全量解析次数(测试用):code_block 的 build 级高亮缓存
/// 用它钉住「复制态切换等 rebuild 不重跑语法解析」
@visibleForTesting
int codeSpanCalls = 0;

/// 便捷入口:按 Brightness 选主题;失败回退纯 TextSpan(颜色交给调用方的 style)
TextSpan codeSpan(
  BuildContext context,
  String code,
  String? language, {
  required TextStyle base,
}) {
  codeSpanCalls++;
  final dark = Theme.of(context).brightness == Brightness.dark;
  return _highlightCodeSpan(code, language, base: base, dark: dark) ??
      TextSpan(text: code, style: base);
}
