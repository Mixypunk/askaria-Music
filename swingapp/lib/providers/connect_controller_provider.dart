import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:nsd/nsd.dart' as nsd;
import '../models/song.dart';
import '../services/api_service.dart';

class AskariaDevice {
  final nsd.Service nsdService;
  final String name;
  final String host;
  final int port;

  AskariaDevice({
    required this.nsdService,
    required this.name,
    required this.host,
    required this.port,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AskariaDevice &&
          runtimeType == other.runtimeType &&
          host == other.host &&
          port == other.port;

  @override
  int get hashCode => host.hashCode ^ port.hashCode;
}

class ConnectControllerProvider extends ChangeNotifier {
  nsd.Discovery? _discovery;
  final List<AskariaDevice> _devices = [];
  bool _isScanning = false;

  AskariaDevice? _connectedDevice;
  WebSocket? _socket;

  // State from the connected device
  bool _isPlaying = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Song? _currentSong;

  final SwingApiService _api = SwingApiService();
  bool _disposed = false;

  // Paroles du morceau joué sur l'appareil distant (récupérées par hash).
  String? _lyrics;
  bool _lyricsLoading = false;
  bool _lyricsSynced = false;
  List<Map<String, dynamic>>? _syncedLines;
  List<String>? _unsyncedLines;
  String? _lyricsSongHash;
  int _lyricsRequestId = 0;

  // Getters
  List<AskariaDevice> get devices => _devices;
  bool get isScanning => _isScanning;
  AskariaDevice? get connectedDevice => _connectedDevice;
  String? get connectedDeviceName => _connectedDevice?.name;
  bool get isConnected => _socket != null && _socket!.readyState == WebSocket.open;
  
  bool get isPlaying => _isPlaying;
  Duration get position => _position;
  Duration get duration => _duration;
  Song? get currentSong => _currentSong;
  String? get lyrics => _lyrics;
  bool get lyricsLoading => _lyricsLoading;
  bool get lyricsSynced => _lyricsSynced;
  List<Map<String, dynamic>>? get syncedLines => _syncedLines;
  List<String>? get unsyncedLines => _unsyncedLines;
  bool get hasLyrics =>
      !_lyricsLoading &&
      ((_syncedLines != null && _syncedLines!.isNotEmpty) ||
          (_unsyncedLines != null && _unsyncedLines!.isNotEmpty));
  double get progress {
    final total = _duration.inMilliseconds;
    if (total <= 0) return 0.0;
    return (_position.inMilliseconds / total).clamp(0.0, 1.0);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> startDiscovery() async {
    if (_isScanning) return;
    _isScanning = true;
    _devices.clear();
    _notify();

    try {
      _discovery = await nsd.startDiscovery('_askaria._tcp');
      _discovery!.addListener(() {
        _devices.clear();
        for (final service in _discovery!.services) {
          if (service.host != null && service.port != null) {
            _devices.add(AskariaDevice(
              nsdService: service,
              name: service.name ?? 'Unknown Device',
              host: service.host!,
              port: service.port!,
            ));
          }
        }
        _notify();
      });
    } catch (e) {
      debugPrint('[ConnectController] Discovery error: $e');
      _isScanning = false;
      _notify();
    }
  }

  Future<void> stopDiscovery() async {
    if (_discovery != null) {
      await nsd.stopDiscovery(_discovery!);
      _discovery = null;
    }
    _isScanning = false;
    _notify();
  }

  Future<void> connectTo(AskariaDevice device) async {
    await disconnect(); // Disconnect existing

    try {
      final wsUrl = 'ws://${device.host}:${device.port}/connect';
      debugPrint('[ConnectController] Connecting to $wsUrl');
      _socket = await WebSocket.connect(wsUrl).timeout(const Duration(seconds: 5));
      _connectedDevice = device;
      
      _socket!.listen(
        _handleMessage,
        onDone: () => disconnect(),
        onError: (e) => disconnect(),
      );
      
      _notify();
    } catch (e) {
      debugPrint('[ConnectController] Connection failed: $e');
      await disconnect();
    }
  }

  Future<void> disconnect() async {
    if (_socket != null) {
      await _socket!.close();
      _socket = null;
    }
    _connectedDevice = null;
    _isPlaying = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    _currentSong = null;
    _resetLyrics();
    _notify();
  }

  void _handleMessage(dynamic message) {
    if (message is String) {
      try {
        final data = json.decode(message);
        if (data is Map<String, dynamic> && data['type'] == 'state_update') {
          _isPlaying = data['is_playing'] == true;
          final rawPosition = data['position_ms'];
          final positionMs = rawPosition is num
              ? rawPosition.toInt().clamp(0, 86400000).toInt()
              : 0;
          _position = Duration(milliseconds: positionMs);

          final songData = data['song'];
          if (songData is Map<String, dynamic>) {
            _currentSong = Song.fromJson(songData);
          } else {
            _currentSong = null;
          }

          final rawDuration = data['duration_ms'];
          var durationMs = rawDuration is num
              ? rawDuration.toInt().clamp(0, 86400000).toInt()
              : 0;
          if (durationMs <= 0 && _currentSong != null) {
            durationMs = _currentSong!.duration * 1000;
          }
          _duration = Duration(milliseconds: durationMs);
          _syncLyrics(_currentSong);
          _notify();
        }
      } catch (e) {
        debugPrint('[ConnectController] Parse error: $e');
      }
    }
  }

  // ── Paroles du morceau distant ─────────────────────────────────────────
  void _resetLyrics() {
    _lyricsRequestId++;
    _lyricsSongHash = null;
    _lyrics = null;
    _lyricsLoading = false;
    _lyricsSynced = false;
    _syncedLines = null;
    _unsyncedLines = null;
  }

  void _syncLyrics(Song? song) {
    final hash = song?.hash ?? '';
    if (hash.isEmpty) {
      if (_lyricsSongHash != null ||
          _lyrics != null ||
          _lyricsLoading ||
          _syncedLines != null ||
          _unsyncedLines != null) {
        _resetLyrics();
      }
      return;
    }
    if (hash == _lyricsSongHash) return;

    _lyricsSongHash = hash;
    final requestId = ++_lyricsRequestId;
    _lyrics = null;
    _lyricsSynced = false;
    _syncedLines = null;
    _unsyncedLines = null;
    _lyricsLoading = true;
    unawaited(_loadLyrics(hash, requestId));
  }

  Future<void> _loadLyrics(String songHash, int requestId) async {
    Map<String, dynamic>? result;
    try {
      result = await _api.getLyrics(songHash);
    } catch (_) {
      result = null;
    }
    if (_disposed ||
        requestId != _lyricsRequestId ||
        _currentSong?.hash != songHash) {
      return;
    }

    if (result != null) {
      final raw = result['lyrics'];
      if (raw is List) {
        if (result['synced'] == true) {
          final lines = <Map<String, dynamic>>[];
          for (final entry in raw) {
            if (entry is Map) {
              final time = entry['time'];
              if (time is num) {
                lines.add({
                  'time': time.toInt(),
                  'text': (entry['text'] ?? '').toString(),
                });
              }
            }
          }
          lines.sort((a, b) =>
              (a['time'] as int).compareTo(b['time'] as int));
          if (lines.isNotEmpty) {
            _lyricsSynced = true;
            _syncedLines = lines;
            _lyrics = 'synced';
          }
        } else {
          final lines = raw.map((e) => e.toString()).toList();
          if (lines.isNotEmpty) {
            _unsyncedLines = lines;
            _lyrics = lines.join('\n');
          }
        }
      } else if (raw is String && raw.trim().isNotEmpty) {
        final lines = raw.split('\n');
        _unsyncedLines = lines;
        _lyrics = raw;
      }
    }

    _lyricsLoading = false;
    _notify();
  }

  void _sendCommand(String action, [Map<String, dynamic>? extraParams]) {
    if (!isConnected) return;
    
    final payload = <String, dynamic>{'action': action};
    if (extraParams != null) {
      payload.addAll(extraParams);
    }
    
    _socket!.add(json.encode(payload));
  }

  // --- Remote Control Commands ---
  
  void playSong(Song song) {
    // Transmettre uniquement les métadonnées de présentation au récepteur distant (sans exposer de chemins internes)
    _sendCommand('play', {
      'song': {
        'hash': song.hash,
        'title': song.title,
        'artist': song.artist,
        'album': song.album,
        'duration': song.duration,
        'image': song.image,
      }
    });
  }

  void playPause() {
    _sendCommand('play_pause');
  }

  void next() {
    _sendCommand('next');
  }

  void previous() {
    _sendCommand('previous');
  }

  void seek(Duration pos) {
    _sendCommand('seek', {'position_ms': pos.inMilliseconds});
  }

  @override
  void dispose() {
    _disposed = true;
    _lyricsRequestId++;
    stopDiscovery();
    disconnect();
    super.dispose();
  }
}
