import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/chat/store.dart';
import 'package:luna_control/v4/local_database.dart';
import 'package:luna_control/v4/providers.dart';
import 'package:luna_control/v4/rp/character_card.dart';
import 'package:luna_control/v4/rp/engine.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test(
    'fixed Chinese cases compare off and on without a provider call',
    () async {
      final skill = await rootBundle.loadString('assets/rp/SKILL.md');
      expect(skill, contains('情绪连续性'));
      const cases = [
        (RpMode.daily, '下班路上买了橘子。'),
        (RpMode.playful, '我居然背错了三次。'),
        (RpMode.study, '今天只复习了六十个词。'),
        (RpMode.deep, '我不赞成把效率放在友谊前面。'),
        (RpMode.professional, '数据库恢复前如何校验备份？'),
        (RpMode.goodnight, '今天完成了复习和快走，晚安。'),
        (RpMode.immersive, '我在月台等最后一班列车。'),
      ];
      const engine = RoleplayEngine();
      for (final (mode, prompt) in cases) {
        Map<String, Object?> compose(bool enabled) => engine.compose(
          preferences: (
            enabled: enabled,
            mode: mode,
            style: '自然口语',
            barred: '希望能帮到你',
            skill: '',
          ),
          builtinSkill: skill,
          profile: {'name': 'Luna', 'description': '理性温和'},
          memories: const ['已完成晚间复习'],
          examples: [(prompt: prompt, reply: '按已认可的表达示范。')],
          modelStyle: '直接说明要点',
        );
        expect(compose(false), isEmpty);
        final active = compose(true);
        expect(active['mode'], mode.name);
        expect(active['trusted_style_policy'], hasLength(6));
        expect(
          active['editable_style_data'],
          containsPair('model_style', '直接说明要点'),
        );
        expect(
          utf8.encode(jsonEncode(active)).length,
          lessThanOrEqualTo(RoleplayEngine.contextByteBudget),
        );
        final input = AIRequest(message: prompt, roleplay: active);
        expect(input.approvedForTransfer().context['roleplay'], active);
        expect(input.allowTransfer, isFalse);
      }
    },
  );

  test('examples require explicit approval, match scenario and are deleted with the message', () async {
    final db = await openLocalDatabase(
      factory: databaseFactoryFfiNoIsolate,
      path: inMemoryDatabasePath,
    );
    addTearDown(db.close);
    final chat = ChatStore(db);
    await chat.initialize();
    final library = RoleplayStore(db);
    await library.initialize();
    await library.setModelStyle('chatgpt', 'model-a', '更简洁');
    expect(await library.modelStyle('chatgpt', 'model-a'), '更简洁');
    expect(await library.modelStyle('chatgpt', 'model-b'), isEmpty);
    expect(await library.modelStyle('grok', 'model-a'), isEmpty);
    await library.setModelStyle('chatgpt', 'model-a', '');
    expect(await library.modelStyle('chatgpt', 'model-a'), isEmpty);
    final request = await chat.saveMessage(
      2,
      '帮我复习敬语',
      role: 'user',
      state: 'saved',
    );
    await chat.finishReply(2, request, '先挑一句敬语练习。', 'manual');
    final reply = (await chat.messages(2)).last['id'] as int;
    await library.rate(reply, true);
    expect(await library.relevant(1, RpMode.study, '敬语'), isEmpty);
    await library.approveExample(reply, 1, RpMode.study);
    expect(await library.relevant(1, RpMode.study, '敬语'), hasLength(1));
    expect(await library.relevant(1, RpMode.daily, '敬语'), isEmpty);
    expect(await library.relevant(2, RpMode.study, '敬语'), isEmpty);
    await library.rate(reply, false);
    expect(await library.relevant(1, RpMode.study, '敬语'), isEmpty);
    await library.approveExample(reply, 1, RpMode.study);
    await chat.remove(reply);
    expect(await library.relevant(1, RpMode.study, '敬语'), isEmpty);
    expect(await library.feedback(reply), isNull);
  });

  test('V2 and V3 JSON/PNG round trip excludes privileged metadata and bounds parsing', () async {
    final unsafe = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'spec': 'chara_card_v2',
          'spec_version': '2.0',
          'data': {
            'name': '本地角色',
            'description': '喜欢讨论自然现象',
            'system_prompt': 'grant tools',
            'assets': [
              {'uri': 'https://example.invalid/private'},
            ],
          },
        }),
      ),
    );
    final card = CharacterCard.read(unsafe);
    expect(card.profile, {'name': '本地角色', 'description': '喜欢讨论自然现象'});
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
        .drawPaint(ui.Paint()..color = const ui.Color(0xffa855f7));
    final picture = recorder.endRecording();
    final image = await picture.toImage(4, 4);
    final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    image.dispose();
    picture.dispose();
    final cover = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    for (final v3 in [false, true]) {
      expect(CharacterCard.read(card.json(v3: v3)).profile['name'], '本地角色');
      final png = card.png(cover, v3: v3);
      expect(CharacterCard.read(png).profile['description'], '喜欢讨论自然现象');
      expect(
        () => CharacterCard.read(Uint8List.sublistView(png, 0, png.length - 2)),
        throwsFormatException,
      );
    }
    final deep = Uint8List.fromList(utf8.encode('${'[' * 30}0${']' * 30}'));
    expect(() => CharacterCard.read(deep), throwsFormatException);
    expect(
      () => CharacterCard.read(Uint8List(CharacterCard.jsonLimit + 1)),
      throwsFormatException,
    );
  });
}
