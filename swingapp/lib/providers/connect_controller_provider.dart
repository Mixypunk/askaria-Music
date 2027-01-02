import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:nsd/nsd.dart' as nsd;
import '../models/song.dart';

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
  double get progress {
    final total = _duration.inMilliseconds;
    if (total <= 0) return 0.0;
    return (_position.inMilliseconds / total).clamp(0.0, 1.0);
  }

  Future<void> startDiscovery() async {
    if (_isScanning) return;
    _isScanning = true;
    _devices.clear();
    notifyListeners();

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
        notifyListeners();
      });
    } catch (e) {
      debugPrint('[ConnectController] Discovery error: $e');
      _isScanning = false;
      notifyListeners();
    }
  }

  Future<void> stopDiscovery() async {
    if (_discovery != null) {
      await nsd.stopDiscovery(_discovery!);
      _discovery = null;
    }
    _isScanning = false;
    notifyListeners();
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
      
      notifyListeners();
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
    notifyListeners();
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
          notifyListeners();
        }
      } catch (e) {
        debugPrint('[ConnectController] Parse error: $e');
      }
    }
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
    stopDiscovery();
    disconnect();
    super.dispose();
  }
}
