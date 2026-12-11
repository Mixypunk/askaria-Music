import 'package:flutter_test/flutter_test.dart';
import 'package:askaria/providers/downloads_provider.dart';

void main() {
  group('OfflineDownloadProgress', () {
    test('fraction vaut null tant que la taille est inconnue', () {
      final p = OfflineDownloadProgress(hash: 'h', title: 'Titre');

      expect(p.fraction, isNull);
      p.total = 0;
      expect(p.fraction, isNull);
      p.total = -1;
      expect(p.fraction, isNull);
    });

    test('fraction est bornée entre 0 et 1', () {
      final p = OfflineDownloadProgress(hash: 'h', title: 'Titre');
      p.total = 100;

      expect(p.fraction, 0.0);
      p.received = 25;
      expect(p.fraction, 0.25);
      p.received = 100;
      expect(p.fraction, 1.0);
      p.received = 250;
      expect(p.fraction, 1.0);
    });
  });
}
