import 'dart:typed_data';
import 'package:bigma_lms/models.dart';
import 'package:bigma_lms/pages/admin.dart' show csvCells;
import 'package:bigma_lms/repo/demo_repo.dart';
import 'package:bigma_lms/widgets/common.dart' show initialsOf;
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CSV import', () {
    test('quoted name with a comma stays one cell', () {
      expect(csvCells('"Budi Santoso, S.Kom.",budi@contoh.co.id,Penjualan,Staf'),
          ['Budi Santoso, S.Kom.', 'budi@contoh.co.id', 'Penjualan', 'Staf']);
    });
    test('semicolon files from Excel', () {
      expect(csvCells('Rina;rina@contoh.co.id;Gudang, Lantai 2;Staf'), ['Rina', 'rina@contoh.co.id', 'Gudang, Lantai 2', 'Staf']);
    });
    test('double quotes inside a quoted cell', () {
      expect(csvCells('"Andi ""Ucok"" Saputra",andi@contoh.co.id'), ['Andi "Ucok" Saputra', 'andi@contoh.co.id']);
    });
  });

  test('file types', () {
    expect(mimeFor('logo.PNG'), 'image/png');
    expect(mimeFor('materi.pdf'), 'application/pdf');
    expect(mimeFor('video.mp4'), 'video/mp4');
    expect(mimeFor('script.svg'), isNull);
  });

  test('initials never crash', () {
    expect(initialsOf(''), '?');
    expect(initialsOf('  '), '?');
    expect(initialsOf(hiddenName), '?');
    expect(initialsOf('Rina Wulandari'), 'RW');
  });

  test('demo leaderboard hides name and division of people who opted out', () async {
    final r = DemoRepo();
    await r.signIn('rina.wulandari@contohsejahtera.example', DemoRepo.demoPassword);
    final rows = await r.leaderboard();
    final hidden = rows.where((x) => x.name == hiddenName).toList();
    expect(hidden, isNotEmpty);
    expect(hidden.every((x) => x.dept == null), isTrue);
    expect(rows.any((x) => x.name.startsWith('Karyawan ')), isFalse);
  });

  test('demo logo upload refuses a video and accepts a PNG', () async {
    final r = DemoRepo();
    await r.signIn('hendra.dharma@contohsejahtera.example', DemoRepo.demoPassword);
    expect(() => r.uploadLogo(Uint8List(4), 'x.mp4'), throwsA(isA<Exception>()));
    expect(await r.uploadLogo(Uint8List(4), 'x.png'), startsWith('data:image/png'));
  });
}
