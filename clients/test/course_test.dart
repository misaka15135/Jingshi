import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jingshi/core/course.dart';
import 'package:jingshi/core/domain.dart';

void main() {
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('jingshi-course-');
  });
  tearDown(() {
    root.deleteSync(recursive: true);
  });
  File makeSlides(Map<String, String> parts) {
    final deck = Archive();
    for (final entry in parts.entries) {
      deck.addFile(ArchiveFile.bytes(entry.key, utf8.encode(entry.value)));
    }
    return File('${root.path}/deck.pptx')
      ..writeAsBytesSync(ZipEncoder().encode(deck));
  }

  const first =
      '<p:sld xmlns:p="ppt" xmlns:a="a"><a:p><a:r><a:t>Hu</a:t></a:r>'
      '<a:r><a:t>BERT &amp; SSL</a:t></a:r></a:p></p:sld>';
  const second =
      '<p:sld xmlns:p="ppt" xmlns:a="a"><a:p><a:t>CTC 对齐</a:t></a:p></p:sld>';
  test('按课件放映次序定位。空页保留页码，忽略未引用页和外链', () async {
    final file = makeSlides({
      'ppt/presentation.xml':
          '<p:presentation xmlns:p="ppt" xmlns:r="rel"><p:sldIdLst>'
          '<p:sldId id="9" r:id="rA"/><p:sldId id="1" r:id="rEmpty"/>'
          '<p:sldId id="5" r:id="rB"/></p:sldIdLst></p:presentation>',
      'ppt/_rels/presentation.xml.rels':
          '<Relationships>'
          '<Relationship Id="rB" Type="p/slide" Target="/ppt/slides/slide1.xml"/>'
          '<Relationship Id="rA" Type="p/slide" Target="slides/slide2.xml"/>'
          '<Relationship Id="rEmpty" Type="p/slide" TargetMode="External" Target="slides/slide3.xml"/>'
          '</Relationships>',
      'ppt/slides/slide2.xml': first,
      'ppt/slides/slide1.xml': second,
      'ppt/slides/slide3.xml': '<p><t>IGNORED</t></p>',
      'ppt/slides/slide4.xml': '<p><t>EXTRA</t></p>',
      'ppt/notesSlides/notesSlide2.xml': '<p><t>SECRET</t></p>',
    });
    final d = await Deck.load(file.path, 'ch12 SSL.pptx');
    expect(d.pages.map((p) => p.$1), [1, 3]);
    expect(d.pages.first.$2, 'HuBERT & SSL');
    expect(d.terms, containsAll(['SSL', 'BERT', 'CTC', '对齐', '自监督']));
    expect(d.suggest('然后再介绍 HuBERT'), contains('第 1 页'));
    expect(d.suggest('C T C 对齐'), contains('第 3 页'));
    expect(d.suggest('没有证据'), isEmpty);
    final stored = jsonEncode(
      Plan(title: '语音识别', terms: '大模型', deck: d).toJson(),
    );
    expect(
      stored,
      isNot(
        contains(
          RegExp('IGNORED|EXTRA|SECRET|deck.pptx|${RegExp.escape(root.path)}'),
        ),
      ),
    );
    final restored = Plan.fromJson(jsonDecode(stored));
    expect(restored.deck!.pages.last.$1, 3);
    expect(restored.hints, containsAll(['大模型', 'SSL', 'CTC']));
  });
  test('文件名可扩展相关提示词。两个候选页的证据同样强时不猜测', () async {
    final f = makeSlides({
      'ppt/slides/slide2.xml': first,
      'ppt/slides/slide1.xml': first,
    });
    final d = await Deck.load(f.path, 'ch11 AttentionBasedModels.pptx');
    expect(d.terms, containsAll(['注意力', 'decoder', 'Transformer']));
    expect(d.suggest('HuBERT'), isEmpty);
    expect(topicHints('计算机视觉 图像分割'), contains('像素'));
  });
  test('空课件和无效文档声明给出明确错误', () async {
    final f = makeSlides({'ppt/media/pic.txt': 'a'});
    await expectLater(Deck.load(f.path, 'A.pptx'), throwsFormatException);
    final invalid = makeSlides({
      'ppt/slides/slide1.xml': '<!DOCTYPE data><p><t>CTC</t></p>',
    });
    await expectLater(Deck.load(invalid.path, 'B.pptx'), throwsFormatException);
  });
}
