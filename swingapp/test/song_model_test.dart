import 'package:flutter_test/flutter_test.dart';
import 'package:askaria/models/song.dart';

void main() {
  group('Song.fromJson', () {
    test('lit les artistes multiples et les champs serveur', () {
      final song = Song.fromJson({
        'trackhash': 'abc',
        'title': 'Titre',
        'album': 'Album',
        'albumhash': 'alb',
        'duration': '215',
        'track': 3,
        'filepath': '/music/01 - Titre.flac',
        'image': 'alb.webp',
        'artists': [
          {'name': 'Artiste A', 'artisthash': 'ha'},
          {'name': 'Artiste B', 'artisthash': 'hb'},
        ],
      });

      expect(song.hash, 'abc');
      expect(song.title, 'Titre');
      expect(song.artist, 'Artiste A, Artiste B');
      expect(song.artistHash, 'ha');
      expect(song.albumHash, 'alb');
      expect(song.duration, 215);
      expect(song.trackNumber, 3);
      expect(song.formattedDuration, '3:35');
      expect(song.isLossless, isTrue);
      expect(song.audioFormat, 'FLAC');
    });

    test('replie sur albumartist et tolère les champs absents', () {
      final song = Song.fromJson({'hash': 'x', 'albumartist': 'Artiste C'});

      expect(song.hash, 'x');
      expect(song.title, 'Unknown');
      expect(song.artist, 'Artiste C');
      expect(song.album, 'Unknown Album');
      expect(song.albumHash, '');
      expect(song.artistHash, '');
      expect(song.duration, 0);
      expect(song.formattedDuration, '0:00');
      expect(song.isLossless, isFalse);
      expect(song.audioFormat, '');
    });

    test('accepte des valeurs numériques déjà entières', () {
      final song = Song.fromJson({'hash': 'y', 'duration': 61, 'track': '7'});

      expect(song.duration, 61);
      expect(song.trackNumber, 7);
      expect(song.formattedDuration, '1:01');
    });
  });

  group('Song.fromDeezer', () {
    test('préfixe le hash et utilise le preview comme source', () {
      final song = Song.fromDeezer({
        'id': 42,
        'title': 'Extrait',
        'duration': 30,
        'preview': 'https://example.com/preview.mp3',
        'artist': {'name': 'Deezer Artist'},
        'album': {
          'title': 'Deezer Album',
          'cover_xl': 'https://example.com/cover.jpg',
        },
      });

      expect(song.hash, 'dz_42');
      expect(song.title, 'Extrait');
      expect(song.artist, 'Deezer Artist');
      expect(song.album, 'Deezer Album');
      expect(song.filepath, 'https://example.com/preview.mp3');
      expect(song.image, 'https://example.com/cover.jpg');
      expect(song.formattedDuration, '0:30');
    });
  });

  group('Song ==', () {
    test('compare uniquement le hash', () {
      final a = Song(
        hash: 'h',
        title: 'A',
        artist: '',
        album: '',
        albumHash: '',
        artistHash: '',
        duration: 1,
      );
      final b = Song(
        hash: 'h',
        title: 'B',
        artist: '',
        album: '',
        albumHash: '',
        artistHash: '',
        duration: 2,
      );

      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == const Song(
        hash: 'autre',
        title: 'A',
        artist: '',
        album: '',
        albumHash: '',
        artistHash: '',
        duration: 1,
      ), isFalse);
    });
  });
}
