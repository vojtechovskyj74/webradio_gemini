import 'dart:io';
import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:audio_service/audio_service.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:just_audio/just_audio.dart';

// =========================================================
// 1. ROZŠÍŘENÝ AUDIO HANDLER PRO ROLETKU I MÍSTNÍ PŘEHRÁVÁNÍ
// =========================================================
class RadioAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  final AudioPlayer player = AudioPlayer(); // Audio engine pro mobil
  Function(String)? onCommand;
  bool isLocalMode = false;

  RadioAudioHandler() {
    // Inicializace výchozího stavu bezpečně
    playbackState.add(
      PlaybackState(
        playing: false,
        processingState: AudioProcessingState.ready,
        controls: const [
          MediaControl.skipToPrevious,
          MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.pause,
          MediaAction.play,
          MediaAction.skipToNext,
          MediaAction.skipToPrevious,
        },
        androidCompactActionIndices: const [0, 1, 2],
      ),
    );

    // Načítání stavu místního přehrávače - aktivní POUZE v režimu TEL (Local Mode)
    player.playerStateStream.listen((state) {
      if (isLocalMode && !playbackState.isClosed) {
        playbackState.add(_transformEvent(state));
      }
    });
  }

  PlaybackState _transformEvent(PlayerState state) {
    final playing = state.playing;
    return PlaybackState(
      playing: playing,
      processingState: const {
            ProcessingState.idle: AudioProcessingState.idle,
            ProcessingState.loading: AudioProcessingState.loading,
            ProcessingState.buffering: AudioProcessingState.buffering,
            ProcessingState.ready: AudioProcessingState.ready,
            ProcessingState.completed: AudioProcessingState.completed,
          }[state.processingState] ??
          AudioProcessingState.idle, // Bezpečný fallback
      controls: [
        MediaControl.skipToPrevious,
        playing ? MediaControl.pause : MediaControl.play,
        MediaControl.skipToNext,
      ],
      androidCompactActionIndices: const [0, 1, 2],
    );
  }

  Future<void> playStream(String url, MediaItem item) async {
    mediaItem.add(item);
    try {
      await player.stop();
      await player.setAudioSource(AudioSource.uri(Uri.parse(url)));
      player.play();
    } catch (e) {
      debugPrint("Chyba spuštění streamu: $e");
    }
  }

  Future<void> stopStream() async {
    try {
      await player.stop();
    } catch (e) {
      debugPrint("Chyba zastavení streamu: $e");
    }
  }

  @override
  Future<void> play() async {
    if (isLocalMode) {
      await player.play();
    } else {
      onCommand?.call("POWER");
    }
  }

  @override
  Future<void> pause() async {
    if (isLocalMode) {
      await player.pause();
    } else {
      onCommand?.call("POWER");
    }
  }

  @override
  Future<void> skipToNext() async => onCommand?.call("NEXT");
  @override
  Future<void> skipToPrevious() async => onCommand?.call("PREV");
}

late RadioAudioHandler _audioHandler;

Future<void> main() async {
  try {
    WidgetsFlutterBinding.ensureInitialized();
    _audioHandler = await AudioService.init(
      builder: () => RadioAudioHandler(),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.gemini.radio',
        androidNotificationChannelName: 'Gemini Rádio',
        androidNotificationOngoing: true,
        androidNotificationIcon: 'mipmap/launcher_icon',
      ),
    );
    runApp(const RadioApp());
  } catch (e, stackTrace) {
    runApp(MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: Colors.red.shade900,
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Text(
              "CHYBA STARTU:\n\n$e\n\n$stackTrace",
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ),
    ));
  }
}

class RadioApp extends StatelessWidget {
  const RadioApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Gemini Rádio',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          scaffoldBackgroundColor: const Color(0xFF121212),
          useMaterial3: true,
        ),
        home: const RadioScreen(),
      );
}

class RadioScreen extends StatefulWidget {
  const RadioScreen({super.key});
  @override
  State<RadioScreen> createState() => _RadioScreenState();
}

class _RadioScreenState extends State<RadioScreen> {
  WebSocketChannel? _channel;
  Timer? _reconnectTimer;
  Timer? _sleepCountdownTimer;
  int _sleepRemainingSeconds = 0;

  final TextEditingController _ipController =
      TextEditingController(text: "192.168.");
  final TextEditingController _bgUrlController = TextEditingController();

  List<String> _knownIps = [
    "192.168.31.102",
    "10.99.4.125",
    "10.227.67.125",
    "10.14.58.125"
  ];
  bool _isScanning = false;

  bool _isConnected = false,
      _isPlaying = false,
      _showEq = false,
      _showWallpaperMenu = false;

  bool _isLocalMode =
      false; // false = ESP32 Ovladač, true = TEL Místní přehrávač

  double _volume = 50, _eqLow = 0, _eqMid = 0, _eqHigh = 0;
  String _currentStation = "Odpojeno", _currentSong = "Připoj se";
  String _outputMode = "SPK";
  String _fwVersion = "N/A";
  String _appVersion = "Načítám...";
  int _activeIndex = -1;

  String _bgUrl =
      "https://c4.wallpaperflare.com/wallpaper/58/885/202/silhouette-of-lighthouse-on-the-island-during-nighttime-wallpaper-preview.jpg";

  final List<String> _presetWallpapers = [
    "https://c4.wallpaperflare.com/wallpaper/58/885/202/silhouette-of-lighthouse-on-the-island-during-nighttime-wallpaper-preview.jpg",
    "https://c4.wallpaperflare.com/wallpaper/748/498/513/sky-mountains-portrait-display-night-wallpaper-preview.jpg",
    "https://c4.wallpaperflare.com/wallpaper/856/366/519/nature-landscape-portrait-display-aurorae-wallpaper-preview.jpg",
    "https://c4.wallpaperflare.com/wallpaper/959/1011/731/digital-art-colorful-wallpaper-preview.jpg",
    "https://c4.wallpaperflare.com/wallpaper/791/891/626/space-vertical-wallpaper-preview.jpg",
    "https://c4.wallpaperflare.com/wallpaper/664/683/669/space-galaxy-vertical-portrait-display-wallpaper-preview.jpg",
    "https://c4.wallpaperflare.com/wallpaper/141/564/859/aerial-photo-of-trees-near-body-of-water-under-gray-clouds-lake-wanaka-lake-wanaka-wallpaper-preview.jpg",
    "https://github.com/vojtechovskyj74/Tapety-/blob/main/depositphotos_38646369-stock-photo-sunflowers-on-blue-sky-background.jpg?raw=true",
    "https://c4.wallpaperflare.com/wallpaper/731/626/323/lavender-field-starry-sky-horizon-wallpaper-preview.jpg",
    "https://st.depositphotos.com/1000580/4405/i/950/depositphotos_44052373-stock-photo-spring-flower-meadow.jpg",
    "https://static8.depositphotos.com/1543046/1016/i/600/depositphotos_10168799-stock-photo-flowering-meadow.jpg",
    "https://st.depositphotos.com/3086563/4674/i/450/depositphotos_46741989-stock-photo-wild-flowers-blooming-over-blue.jpg",
    "https://st2.depositphotos.com/1027675/5184/i/450/depositphotos_51849749-stock-photo-flower-field-in-the-night.jpg",
    "https://static3.depositphotos.com/1000947/148/i/450/depositphotos_1482384-stock-photo-elegant-design-fantastic-series.jpg",
    "https://static7.depositphotos.com/1222693/714/i/450/depositphotos_7149683-stock-photo-abstract-form.jpg",
    "https://github.com/vojtechovskyj74/Tapety-/blob/main/157109-azul-manzana-morado-violeta-agua-x750.jpg?raw=true",
    "https://github.com/vojtechovskyj74/Tapety-/blob/main/duha_horizont.jpg?raw=true",
    "https://st.depositphotos.com/2172801/2350/i/450/depositphotos_23503269-stock-photo-wonderful-abstract-decorative-stripe-background.jpg",
    "https://st3.depositphotos.com/28747138/36200/v/450/depositphotos_362001024-stock-illustration-green-yellow-dynamic-background-vector.jpg",
    "https://github.com/vojtechovskyj74/Tapety-/blob/main/5d1aa45d-5647-41f3-aae5-3287f57944d0.jpeg?raw=true",
    "https://github.com/vojtechovskyj74/Tapety-/blob/main/wallpaperflare.com_wallpaper%20(7).jpg?raw=true",
  ];

  final List<Map<String, String>> stations = [
    {
      "name": "Evropa 2",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/Evropa_2_Logo-obrys-bila.png?raw=true",
      "url":
          "http://playerservices.streamtheworld.com/api/livestream-redirect/EVROPA2AAC.aac"
    },
    {
      "name": "Kiss",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/Logo_Radio_Kiss.svg.png?raw=true",
      "url": "http://icecast1.play.cz/kiss128.mp3"
    },
    {
      "name": "Bonton",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/bonton-logo_barva_outline_RGB.png?raw=true",
      "url": "http://ice.actve.net/fm-bonton-128"
    },
    {
      "name": "Signal",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/Logo_Sign%C3%A1l_r%C3%A1dia.png?raw=true",
      "url": "http://icecast1.play.cz/signal128.mp3"
    },
    {
      "name": "Fajn",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/Logo_Fajn_Radio.obrys%20bily.png?raw=true",
      "url": "http://ice.abradio.cz/fajn128.mp3"
    },
    {
      "name": "City",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/Logo_Hitr%C3%A1dia_City_obrys.png?raw=true",
      "url": "http://ice.abradio.cz/cityfm128.mp3"
    },
    {
      "name": "CS Radio",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/CS%20Radio.png?raw=true",
      "url": "http://gw2.mysoft.cz:8000/csradio128"
    },
    {
      "name": "E2 CS Hity",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/E2_CS.png?raw=true",
      "url": "http://ice.actve.net/web-e2-csweb"
    },
    {
      "name": "Cesky Blanik",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/blanik-cz.png?raw=true",
      "url": "http://ice.abradio.cz/blanikcz128.mp3"
    },
    {
      "name": "Blanik",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/R%C3%A1dio_Blan%C3%ADk.png?raw=true",
      "url": "http://ice.abradio.cz/blanikfm128.mp3"
    },
    {
      "name": "Cesky Impuls",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/cesky%20impuls%202-rem-obrys.png?raw=true",
      "url": "http://icecast6.play.cz/cesky-impuls.mp3"
    },
    {
      "name": "Impuls",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/R%C3%A1dio_Impuls.png?raw=true",
      "url": "http://icecast1.play.cz/impuls128.mp3"
    },
    {
      "name": "Country radio",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/Country_Radio.png?raw=true",
      "url": "http://icecast4.play.cz/country128.mp3"
    },
    {
      "name": "Beat",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/BEAT-rem-obrys.png?raw=true",
      "url": "http://icecast2.play.cz/radiobeat128.mp3"
    },
    {
      "name": "Relax",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/LOGO-RELAX.png?raw=true",
      "url": "http://icecast7.play.cz/relax128.mp3"
    },
    {
      "name": "Radio 1",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/Radio-1-.jpeg?raw=true",
      "url": "http://icecast5.play.cz/radio1-128.mp3"
    },
    {
      "name": "Helax",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/helax.png?raw=true",
      "url":
          "http://playerservices.streamtheworld.com/api/livestream-redirect/RADIO_HELAXAAC.aac"
    },
    {
      "name": "Frekvence 1",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/Frekvence_1.png?raw=true",
      "url": "http://ice.actve.net/fm-frekvence1-128"
    },
    {
      "name": "Exclusively PSB",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/PSB-rm-obrys.png?raw=true",
      "url": "http://nl4.mystreaming.net/er/petshopboys/icecast.audio"
    },
    {
      "name": "M.Jackson",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/jackson%20-remove-%20obrys.png?raw=true",
      "url": "http://streaming.exclusive.radio/er/michaeljackson/icecast.audio"
    },
    {
      "name": "Madona",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/madonna-%20remove-%20obrys.png?raw=true",
      "url": "http://nl4.mystreaming.net/er/madonna/icecast.audio"
    },
    {
      "name": "Phill Colins",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/colins-removebg-preview.png?raw=true",
      "url": "http://streaming.exclusive.radio/er/philcollins/icecast.audio"
    },
    {
      "name": "Metalica",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/Metallica_rem-obrys.png?raw=true",
      "url": "http://streaming.exclusive.radio/er/metallica/icecast.audio"
    },
    {
      "name": "Tommorowland",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/tomorrowland.png?raw=true",
      "url":
          "http://play.ilovemusic.de/ilm-itomorrowland_one_world_radio_germany"
    },
    {
      "name": "CRo Radiozurnal",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/CRo_Radiozurnal_logo.png?raw=true",
      "url": "http://icecast7.play.cz/cro1-128.mp3"
    },
    {
      "name": "CRo Dvojka",
      "logo":
          "https://raw.githubusercontent.com/vojtechovskyj74/Loga/refs/heads/main/CRo_Dvojka_logo.png",
      "url": "http://icecast6.play.cz/cro2-128.mp3"
    },
    {
      "name": "CRo Vltava",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/%C4%8CRo,_%C4%8Cesk%C3%BD_rozhlas,_Vltava,_Logo.png?raw=true",
      "url": "http://icecast6.play.cz/cro3-128.mp3"
    },
    {
      "name": "Radio Diana",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/diana-removebg-obrys.png?raw=true",
      "url": "http://westradio.cz/radio/8010/radio.mp3"
    },
    {
      "name": "Radio Humor",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/radiohumor-removebg-obrys%201,5.png?raw=true",
      "url":
          "http://playerservices.streamtheworld.com/api/livestream-redirect/RADIO_HUMOR.aac"
    },
    {
      "name": "Radio Povidka",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/povidka.png?raw=true",
      "url": "http://ice2.abradio.cz/povidka128.aac"
    },
    {
      "name": "Radio Pohadka",
      "logo":
          "https://github.com/vojtechovskyj74/Loga/blob/main/pohadka.png?raw=true",
      "url": "http://ice3.abradio.cz/pohadka128.mp3"
    },
  ];

  @override
  void initState() {
    super.initState();
    _loadAppVersion();
    _loadSettings();

    _audioHandler.onCommand = (cmd) {
      if (cmd == "NEXT") {
        _changeStationOffset(1);
      } else if (cmd == "PREV") {
        _changeStationOffset(-1);
      } else {
        if (!_isLocalMode) _sendCommand(cmd);
      }
    };

    _audioHandler.playbackState.listen((state) {
      if (mounted) {
        setState(() {
          _isPlaying = state.playing;
        });
      }
    });

    _audioHandler.player.icyMetadataStream.listen((metadata) {
      if (_isLocalMode && metadata != null && mounted) {
        final title = metadata.info?.title;
        if (title != null && title.isNotEmpty) {
          setState(() {
            _currentSong = title;
          });
          _audioHandler.mediaItem.add(
            MediaItem(
              id: _currentStation,
              title: _currentStation,
              artist: title,
              artUri: _activeIndex >= 0
                  ? Uri.parse(stations[_activeIndex]["logo"]!)
                  : null,
            ),
          );
        }
      }
    });

    VolumeController.instance.showSystemUI = false;
    VolumeController.instance.addListener((volume) {
      int newVol = (volume * 100).round();
      if (newVol != _volume.toInt()) {
        if (mounted) setState(() => _volume = newVol.toDouble());
        if (!_isLocalMode) _sendCommand("VOL:$newVol");
      }
    });
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _sleepCountdownTimer?.cancel();
    _channel?.sink.close();
    _bgUrlController.dispose();
    super.dispose();
  }

  Future<void> _loadAppVersion() async {
    PackageInfo packageInfo = await PackageInfo.fromPlatform();
    if (mounted) {
      setState(() {
        _appVersion = packageInfo.version;
      });
    }
  }

  void _startSleepCountdown(int minutes) {
    _sleepCountdownTimer?.cancel();
    if (mounted) {
      setState(() {
        _sleepRemainingSeconds = minutes * 60;
      });
    }

    if (_sleepRemainingSeconds <= 0) return;

    _sleepCountdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        if (_sleepRemainingSeconds > 0) {
          _sleepRemainingSeconds--;
        } else {
          _sleepCountdownTimer?.cancel();
          if (_isLocalMode && _isPlaying) {
            _audioHandler.pause();
          }
        }
      });
    });
  }

  void _changeStationOffset(int offset) {
    if (stations.isEmpty) return;
    int current = _activeIndex < 0 ? 0 : _activeIndex;
    int newIndex = (current + offset) % stations.length;
    if (newIndex < 0) newIndex = stations.length - 1;

    if (mounted) setState(() => _activeIndex = newIndex);

    if (_isLocalMode) {
      _playLocalStation(newIndex);
    } else {
      _sendCommand("SET:$newIndex");
    }
  }

  void _playLocalStation(int index) {
    final station = stations[index];
    if (mounted) {
      setState(() {
        _currentStation = station["name"]!;
        _currentSong = "Načítám stream...";
      });
    }

    _audioHandler.playStream(
      station["url"]!,
      MediaItem(
        id: station["name"]!,
        title: station["name"]!,
        artist: "Místní přehrávání",
        artUri: Uri.parse(station["logo"]!),
      ),
    );
  }

  void _changeVolBy(int step) {
    double newVol = _volume + step;
    if (newVol > 100) newVol = 100;
    if (newVol < 0) newVol = 0;

    if (mounted) setState(() => _volume = newVol);
    VolumeController.instance.setVolume(newVol / 100);
    if (!_isLocalMode) _sendCommand("VOL:${newVol.toInt()}");
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        List<String>? savedIps = prefs.getStringList('known_ips');
        if (savedIps != null && savedIps.isNotEmpty) {
          _knownIps = {..._knownIps, ...savedIps}.toList();
        }

        _eqLow = prefs.getDouble('eq_low') ?? 0;
        _eqMid = prefs.getDouble('eq_mid') ?? 0;
        _eqHigh = prefs.getDouble('eq_high') ?? 0;

        String? savedBg = prefs.getString('bg_url');
        if (savedBg != null && savedBg.isNotEmpty) {
          _bgUrl = savedBg;
        }
      });
    }

    _autoConnect(silent: true);
  }

  void _changeWallpaper(String url) async {
    if (mounted) {
      setState(() {
        _bgUrl = url;
        _bgUrlController.clear();
        FocusManager.instance.primaryFocus?.unfocus();
      });
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('bg_url', url);
  }

  Future<void> _autoConnect({bool silent = false}) async {
    if (_isConnected || !mounted || _isScanning) return;

    setState(() {
      _isScanning = true;
      if (!_isLocalMode) {
        _currentStation = "Hledám rádio...";
        _currentSong = "";
      }
    });

    bool found = false;

    for (String ip in _knownIps) {
      try {
        final socket = await Socket.connect(ip, 81,
            timeout: const Duration(milliseconds: 600));
        socket.destroy();

        if (mounted) _ipController.text = ip;
        _connect();
        found = true;
        break;
      } catch (e) {
        continue;
      }
    }

    if (!mounted) return;
    setState(() => _isScanning = false);

    if (!found && !_isLocalMode) {
      if (silent) {
        setState(() {
          _currentStation = "Odpojeno (Čekám na WiFi)";
          _currentSong = "Připojování...";
        });
        _reconnectTimer?.cancel();
        _reconnectTimer = Timer(const Duration(seconds: 5), () {
          if (mounted && !_isConnected) {
            _autoConnect(silent: true);
          }
        });
      } else {
        setState(() {
          _currentStation = "Nenalezeno";
          _currentSong = "Zadej IP ručně";
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Rádio nenalezeno. Zadej IP ručně.")),
        );
        _showConnectionDialog();
      }
    }
  }

  void _handleConnectionDrop() {
    if (!mounted) return;

    _channel?.sink.close();
    if (!_isLocalMode) {
      _sleepCountdownTimer?.cancel();
      _sleepRemainingSeconds = 0;
      setState(() {
        _isConnected = false;
        _isPlaying = false;
        _currentStation = "Spojení ztraceno";
        _currentSong = "Zkouším obnovit...";
      });
    } else {
      setState(() => _isConnected = false);
    }

    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && !_isConnected && !_isScanning) {
        _autoConnect(silent: true);
      }
    });
  }

  void _disconnect() {
    _channel?.sink.close();
    _reconnectTimer?.cancel();
    if (mounted) {
      setState(() {
        _isConnected = false;
        _fwVersion = "N/A";
        if (!_isLocalMode) {
          _isPlaying = false;
          _sleepCountdownTimer?.cancel();
          _sleepRemainingSeconds = 0;
          _currentStation = "Odpojeno";
          _currentSong = "Klikni pro připojení";
        }
      });
    }
  }

  void _sendCommand(String cmd) {
    if (_isConnected) {
      try {
        _channel?.sink.add(cmd);
      } catch (e) {
        debugPrint("Chyba odesílání: $e");
      }
    }
  }

  void _updateAndroidNotification() {
    if (_isLocalMode) return;
    String? logoUrl;
    if (_activeIndex >= 0 && _activeIndex < stations.length) {
      logoUrl = stations[_activeIndex]["logo"];
    }

    _audioHandler.mediaItem.add(
      MediaItem(
        id: _currentStation,
        title: _currentStation,
        artist: _currentSong,
        artUri: logoUrl != null ? Uri.parse(logoUrl) : null,
      ),
    );
  }

  void _connect() async {
    _channel?.sink.close();
    _reconnectTimer?.cancel();

    final prefs = await SharedPreferences.getInstance();
    String currentIp = _ipController.text.trim();

    if (!_knownIps.contains(currentIp)) {
      _knownIps.add(currentIp);
    }
    await prefs.setStringList('known_ips', _knownIps);

    try {
      _channel = WebSocketChannel.connect(Uri.parse('ws://$currentIp:81'));
      if (mounted) setState(() => _isConnected = true);

      _sendEq();

      _channel!.stream.listen(
        (msg) {
          if (!mounted) return;
          try {
            String message = msg.toString().trim();

            if (message.startsWith("FW:")) {
              setState(() => _fwVersion = message.substring(3).trim());
            }

            // Pokud hrajeme lokálně v mobilu, ignorujeme stav přehrávání z ESP32
            if (_isLocalMode) return;

            setState(() {
              if (message.startsWith("POWER:")) {
                bool espPlaying = message.substring(6).trim() == "1";
                _audioHandler.playbackState.add(
                  _audioHandler.playbackState.value.copyWith(
                    playing: espPlaying,
                    processingState: AudioProcessingState.ready,
                    controls: [
                      MediaControl.skipToPrevious,
                      espPlaying ? MediaControl.pause : MediaControl.play,
                      MediaControl.skipToNext,
                    ],
                  ),
                );
              } else if (message.startsWith("VOL:")) {
                _volume =
                    double.tryParse(message.substring(4).trim()) ?? _volume;
                VolumeController.instance.setVolume(_volume / 100);
              } else if (message.startsWith("STATION:")) {
                _currentStation = message.substring(8).trim();
                _activeIndex =
                    stations.indexWhere((s) => s["name"] == _currentStation);
                _updateAndroidNotification();
              } else if (message.startsWith("SONG:")) {
                _currentSong = message.substring(5).trim();
                _updateAndroidNotification();
              } else if (message.startsWith("OUT:")) {
                _outputMode = message.substring(4).trim();
              } else if (message.startsWith("SLEEP:")) {
                int mins = int.tryParse(message.substring(6).trim()) ?? 0;
                _startSleepCountdown(mins);
              }
            });
          } catch (e) {
            debugPrint("Chyba dekódování ESP zprávy: $e");
          }
        },
        onDone: () => _handleConnectionDrop(),
        onError: (error) => _handleConnectionDrop(),
        cancelOnError: true,
      );
    } catch (e) {
      _handleConnectionDrop();
    }
  }

  void _sendEq() async {
    _sendCommand("EQ:${_eqLow.toInt()}:${_eqMid.toInt()}:${_eqHigh.toInt()}");
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('eq_low', _eqLow);
    await prefs.setDouble('eq_mid', _eqMid);
    await prefs.setDouble('eq_high', _eqHigh);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Container(
        decoration: BoxDecoration(
          image: DecorationImage(
            image: NetworkImage(_bgUrl),
            fit: BoxFit.cover,
            colorFilter: ColorFilter.mode(
              Colors.black.withOpacity(0.3),
              BlendMode.darken,
            ),
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              // =========================================================
              // HORNÍ BLOK S NÁZVEM A WIFI (PODLE NÁKRESU)
              // =========================================================
              Container(
                padding: const EdgeInsets.all(15),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.03),
                  border: Border(
                      bottom: BorderSide(
                          color: Colors.white.withOpacity(0.91), width: 1)),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment
                          .start, // Zarovná prvky k hornímu okraji
                      children: [
                        // Levá strana (prázdné místo, aby byl text uprostřed vycentrovaný)
                        //const SizedBox(width: 32),

                        // Střed: Nadpis aplikace
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              "WEBRADIO GEMINI",
                              style: GoogleFonts.dancingScript(
                                fontSize: 28,
                                fontWeight: FontWeight.bold,
                                color: const Color.fromARGB(
                                    255, 243, 19, 3), // Hlavní jasná červená
                                shadows: [
                                  // 1. VRSTVA: Ostrá tmavě červená hrana (vytvoří tloušťku materiálu)
                                  const Shadow(
                                    color: Color.fromARGB(255, 110, 8, 1),
                                    offset: Offset(1.5, 1.5),
                                    blurRadius:
                                        0, // 0 znamená dokonale ostrá hrana
                                  ),
                                  // 2. VRSTVA: Rozpustný černý stín (odlepí text od pozadí do prostoru)
                                  Shadow(
                                    color: Colors.black.withOpacity(0.8),
                                    offset: const Offset(3.5, 3.5),
                                    blurRadius:
                                        4.0, // Jemné rozmazání pro realističnost
                                  ),
                                ],
                              ),
                            ),
                            Text(
                              "APP: $_appVersion | FW: $_fwVersion",
                              style: const TextStyle(
                                  color: Colors.grey,
                                  fontSize: 10,
                                  letterSpacing: 0.5),
                            ),
                          ],
                        ),

                        // Pravá strana: WiFi ikona a pod ní ikona režimu (přesně nad tlačítkem MODE)
                        // PRAVÁ STRANA: WiFi + Text s ikonou režimu + verze hardwaru (FW)
                        // PRAVÁ STRANA: Pouze WiFi + Text s ikonou režimu (BEZ FW)
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment
                              .end, // Zarovná WiFi a režim krásně pod sebe k pravému okraji
                          children: [
                            GestureDetector(
                              onTap: () {
                                if (_isScanning) return;
                                if (_isConnected) {
                                  _disconnect();
                                } else {
                                  _autoConnect(silent: false);
                                }
                              },
                              onLongPress: () => _showConnectionDialog(),
                              child: _isScanning
                                  ? const SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(
                                          color: Colors.orange, strokeWidth: 2))
                                  : Icon(Icons.wifi,
                                      size: 28,
                                      color: _isConnected
                                          ? const Color.fromARGB(
                                              255, 2, 231, 10)
                                          : Colors.red),
                            ),
                            const SizedBox(height: 6), // Malá mezera pod WiFi

                            // TEXT + IKONA REŽIMU
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // Text před ikonou (TEL nebo ESP)
                                Text(
                                  _isLocalMode ? "TELEF." : "RADIO",
                                  style: TextStyle(
                                    color: _isLocalMode
                                        ? const Color.fromARGB(
                                            255, 225, 48, 231)
                                        : const Color.fromARGB(
                                            255, 178, 202, 43),
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                                const SizedBox(
                                    width: 4), // Mezera mezi textem a ikonou

                                // Samotná ikona
                                Icon(
                                  _isLocalMode
                                      ? Icons.phone_android
                                      : Icons.radio,
                                  size: 20,
                                  color: _isLocalMode
                                      ? const Color.fromARGB(255, 177, 74, 236)
                                      : const Color.fromARGB(255, 181, 218, 21),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 15),

                    // =========================================================
                    // UNIFIKOVANÁ LIŠTA 5 TLAČÍTEK (PŘESNĚ PODLE NÁKRESU)
                    // =========================================================
                    Row(
                      children: [
                        // 1. TLAČÍTKO: ON/OFF
                        Expanded(
                          child: _buildBtn(
                            "ON/OFF",
                            _isPlaying
                                ? Colors.green.withOpacity(0.8)
                                : Colors.red.withOpacity(0.8),
                            () {
                              if (_isLocalMode) {
                                if (_isPlaying) {
                                  _audioHandler.pause();
                                } else if (_activeIndex >= 0) {
                                  _playLocalStation(_activeIndex);
                                }
                              } else {
                                _sendCommand("POWER");
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 5),

                        // 2. TLAČÍTKO: SLEEP (Časovač)
                        Expanded(
                          child: PopupMenuButton<int>(
                            color: const Color(0xFF222222),
                            child: Container(
                              height: 40,
                              decoration: BoxDecoration(
                                color: _sleepRemainingSeconds > 0
                                    ? Colors.orange.withOpacity(0.7)
                                    : Colors.white.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: Colors.white.withOpacity(0.2)),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                _sleepRemainingSeconds > 0
                                    ? "${(_sleepRemainingSeconds / 60).ceil()}M"
                                    : "SPÁNEK",
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 11),
                              ),
                            ),
                            onSelected: (v) {
                              if (_isLocalMode) {
                                _startSleepCountdown(v);
                              } else {
                                _sendCommand("SLEEP:$v");
                              }
                            },
                            itemBuilder: (_) => [0, 1, 15, 30, 60, 90, 120]
                                .map((m) => PopupMenuItem(
                                    value: m,
                                    child: Text(m == 0 ? "VYPNUTO" : "$m MIN")))
                                .toList(),
                          ),
                        ),
                        const SizedBox(width: 5),

                        // 3. TLAČÍTKO: WALLP. (Tapeta menu)
                        Expanded(
                          child: _buildBtn(
                            "TAPETA",
                            _showWallpaperMenu
                                ? Colors.cyan.withOpacity(0.7)
                                : Colors.white.withOpacity(0.1),
                            () => setState(() {
                              _showWallpaperMenu = !_showWallpaperMenu;
                              if (_showWallpaperMenu) _showEq = false;
                            }),
                          ),
                        ),
                        const SizedBox(width: 5),

                        // 4. TLAČÍTKO: EQUA (Aktivní jen pro ESP)
                        Expanded(
                          child: _buildBtn(
                            "EQUALIZER",
                            _isLocalMode
                                ? Colors.white.withOpacity(
                                    0.05) // V režimu TEL bude ztmavené
                                : (_showEq
                                    ? Colors.cyan.withOpacity(0.7)
                                    : Colors.white.withOpacity(0.1)),
                            _isLocalMode
                                ? () {} // V režimu TEL nic nedělá
                                : () => setState(() {
                                      _showEq = !_showEq;
                                      if (_showEq) _showWallpaperMenu = false;
                                    }),
                          ),
                        ),
                        const SizedBox(width: 5),

                        // 5. TLAČÍTKO: MODE -> PŘEPÍNAČ NA JEDNO KLIKNUTÍ
                        Expanded(
                          child: _buildBtn(
                            "MODE",
                            _isLocalMode
                                ? const Color.fromARGB(255, 196, 62, 230)
                                    .withOpacity(0.6) // Barva pro telefon
                                : const Color.fromARGB(255, 172, 182, 38)
                                    .withOpacity(0.8), // Barva pro rádio
                            () {
                              setState(() {
                                bool isLocal = !_isLocalMode;

                                _isLocalMode = isLocal;
                                _audioHandler.isLocalMode = isLocal;
                                _showEq = false; // EQ zavřít pro jistotu

                                if (!isLocal) {
                                  // PŘEPNUTÍ NA ESP32 RÁDIO
                                  _audioHandler
                                      .stopStream(); // Vypne hudbu v mobilu
                                  _currentStation = "Režim ESP32";
                                  _currentSong = "Připojování k rádiu...";
                                  _autoConnect(silent: true);
                                } else {
                                  // PŘEPNUTÍ NA TELEFON
                                  _isPlaying =
                                      false; // Zruší zelené svícení tlačítka ON
                                  _disconnect(); // Odpojí komunikaci, šetří ESP32

                                  if (_activeIndex >= 0) {
                                    _currentStation =
                                        stations[_activeIndex]["name"]!;
                                    _currentSong = "Zastaveno (Mobil)";
                                  } else {
                                    _currentStation = "Místní přehrávač";
                                    _currentSong = "Vyber rádio ze seznamu";
                                  }
                                }
                              });
                            },
                          ),
                        ),
                      ],
                    ),

                    // SECTION: EKVALIZÉR BAR
                    if (_showEq && !_isLocalMode)
                      Container(
                        margin: const EdgeInsets.only(top: 10),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.05),
                          borderRadius: BorderRadius.circular(8),
                          border:
                              Border.all(color: Colors.white.withOpacity(0.1)),
                        ),
                        child: Column(
                          children: [
                            _buildEqSlider("Basy", _eqLow,
                                (v) => setState(() => _eqLow = v)),
                            _buildEqSlider("Středy", _eqMid,
                                (v) => setState(() => _eqMid = v)),
                            _buildEqSlider("Výšky", _eqHigh,
                                (v) => setState(() => _eqHigh = v)),
                          ],
                        ),
                      ),

                    // SECTION: TAPETA MENU
                    if (_showWallpaperMenu)
                      Container(
                        margin: const EdgeInsets.only(top: 10),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.05),
                          borderRadius: BorderRadius.circular(8),
                          border:
                              Border.all(color: Colors.white.withOpacity(0.1)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text("Vyber z galerie:",
                                style: TextStyle(
                                    color: Colors.cyan,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold)),
                            const SizedBox(height: 8),
                            SizedBox(
                              height: 50,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: _presetWallpapers.length,
                                separatorBuilder: (ctx, i) =>
                                    const SizedBox(width: 10),
                                itemBuilder: (ctx, i) {
                                  String url = _presetWallpapers[i];
                                  bool isSelected = _bgUrl == url;
                                  return GestureDetector(
                                    onTap: () => _changeWallpaper(url),
                                    child: Container(
                                      width: 50,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                            color: isSelected
                                                ? Colors.cyan
                                                : Colors.transparent,
                                            width: 2),
                                        image: DecorationImage(
                                            image: NetworkImage(url),
                                            fit: BoxFit.cover),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: SizedBox(
                                    height: 35,
                                    child: TextField(
                                      controller: _bgUrlController,
                                      style: const TextStyle(
                                          color: Colors.white, fontSize: 12),
                                      decoration: InputDecoration(
                                        hintText:
                                            "Nebo vlož odkaz na vlastní obrázek...",
                                        hintStyle: TextStyle(
                                            color:
                                                Colors.white.withOpacity(0.4),
                                            fontSize: 11),
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                                horizontal: 10, vertical: 0),
                                        enabledBorder: OutlineInputBorder(
                                            borderSide: BorderSide(
                                                color: Colors.white
                                                    .withOpacity(0.2)),
                                            borderRadius:
                                                BorderRadius.circular(6)),
                                        focusedBorder: OutlineInputBorder(
                                            borderSide: const BorderSide(
                                                color: Colors.cyan),
                                            borderRadius:
                                                BorderRadius.circular(6)),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                ElevatedButton(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor:
                                        Colors.cyan.withOpacity(0.8),
                                    foregroundColor: Colors.white,
                                    minimumSize: const Size(0, 35),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12),
                                    shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(6)),
                                  ),
                                  onPressed: () {
                                    if (_bgUrlController.text.isNotEmpty) {
                                      _changeWallpaper(
                                          _bgUrlController.text.trim());
                                    }
                                  },
                                  child: const Text("OK",
                                      style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 12)),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),

                    const SizedBox(height: 12),

                    // DISPLEJ PRÁVĚ HRAJE
                    Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.05),
                        borderRadius: BorderRadius.circular(8),
                        border:
                            Border.all(color: Colors.white.withOpacity(0.15)),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Stack(
                          children: [
                            if (_activeIndex >= 0 &&
                                _activeIndex < stations.length)
                              Positioned.fill(
                                child: CachedNetworkImage(
                                  imageUrl: stations[_activeIndex]['logo']!,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            if (_activeIndex >= 0 &&
                                _activeIndex < stations.length)
                              Positioned.fill(
                                child: BackdropFilter(
                                  filter: ImageFilter.blur(
                                      sigmaX: 3.0, sigmaY: 3.0),
                                  child: Container(
                                      color: Colors.black.withOpacity(0.5)),
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.all(10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    _isLocalMode
                                        ? "HRAJE TELEFON:"
                                        : "HRAJE ESP32 RÁDIO:",
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                        color: _isLocalMode
                                            ? Colors.grey
                                            : Colors.grey,
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        letterSpacing: 0.5),
                                  ),
                                  Text(
                                    _currentStation,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                        color: _isPlaying
                                            ? const Color.fromARGB(
                                                255, 67, 240, 14)
                                            : Colors.grey,
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold),
                                  ),
                                  Text(
                                    _currentSong,
                                    style: TextStyle(
                                        color: _isPlaying
                                            ? const Color.fromARGB(
                                                251, 50, 224, 247)
                                            : Colors.grey,
                                        fontSize: 14),
                                    textAlign: TextAlign.center,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // =========================================================
              // STŘEDNÍ MŘÍŽKA STANIC
              // =========================================================
              Expanded(
                child: GridView.builder(
                  padding: const EdgeInsets.all(15),
                  physics: const ClampingScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    childAspectRatio: 1.1,
                  ),
                  itemCount: stations.length,
                  itemBuilder: (ctx, i) {
                    bool isActive = _activeIndex == i;
                    return GestureDetector(
                      onTap: () {
                        if (mounted) setState(() => _activeIndex = i);
                        if (_isLocalMode) {
                          _playLocalStation(i);
                        } else {
                          _sendCommand("SET:$i");
                        }
                      },
                      child: GlassContainer(
                        isActive: isActive,
                        padding: const EdgeInsets.all(8),
                        child: Center(
                          child: CachedNetworkImage(
                            imageUrl: stations[i]['logo']!,
                            memCacheWidth: 200,
                            maxWidthDiskCache: 200,
                            placeholder: (context, url) => const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.cyan)),
                            errorWidget: (context, url, error) => Text(
                                stations[i]['name']!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 10)),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),

              // =========================================================
              // SPODNÍ PANEL HLASITOSTI
              // =========================================================
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.03),
                  border: Border(
                      top: BorderSide(
                          color: Colors.white.withOpacity(0.9), width: 1)),
                ),
                child: Row(
                  children: [
                    const Text("VOL:",
                        style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 12)),
                    const SizedBox(width: 10),
                    GestureDetector(
                      onTap: () => _changeVolBy(-2),
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                                color: Colors.white.withOpacity(0.92))),
                        child: const Center(
                            child: Text("-",
                                style: TextStyle(
                                    color: Colors.cyan,
                                    fontSize: 20,
                                    fontWeight: FontWeight.bold))),
                      ),
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                            trackHeight: 4,
                            thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 7),
                            overlayShape: SliderComponentShape.noOverlay),
                        child: Slider(
                          value: _volume,
                          min: 0,
                          max: 100,
                          activeColor: Colors.cyan,
                          inactiveColor: Colors.white.withOpacity(0.3),
                          onChanged: (v) {
                            if (mounted) setState(() => _volume = v);
                            VolumeController.instance.setVolume(v / 100);
                          },
                          onChangeEnd: (v) {
                            if (!_isLocalMode) _sendCommand("VOL:${v.toInt()}");
                          },
                        ),
                      ),
                    ),
                    GestureDetector(
                      onTap: () => _changeVolBy(2),
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                                color: Colors.white.withOpacity(0.92))),
                        child: const Center(
                            child: Text("+",
                                style: TextStyle(
                                    color: Colors.cyan,
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold))),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                        width: 40,
                        child: Text("${_volume.toInt()}%",
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                                color: Colors.cyan,
                                fontWeight: FontWeight.bold,
                                fontSize: 14))),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBtn(String text, Color color, VoidCallback onTap) =>
      ElevatedButton(
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: Colors.white.withOpacity(0.2))),
          padding: EdgeInsets.zero,
          minimumSize: const Size(0, 40),
          elevation: 0,
        ),
        onPressed: onTap,
        child: Text(text,
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
      );

  Widget _buildEqSlider(
          String label, double val, ValueChanged<double> onChanged) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(
                  color: Colors.cyan,
                  fontSize: 12,
                  fontWeight: FontWeight.bold)),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
                trackHeight: 4,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
                overlayShape: SliderComponentShape.noOverlay),
            child: Slider(
              value: val,
              min: -20,
              max: 6,
              activeColor: Colors.cyan,
              inactiveColor: Colors.white.withOpacity(0.3),
              onChanged: onChanged,
              onChangeEnd: (_) => _sendEq(),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text("-20",
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.5), fontSize: 10)),
              Text("+6",
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.5), fontSize: 10)),
            ],
          ),
          const SizedBox(height: 5),
        ],
      );

  void _showConnectionDialog() => showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF222222),
          title: const Text("IP adresa rádia",
              style: TextStyle(color: Colors.white)),
          content: TextField(
            controller: _ipController,
            keyboardType: TextInputType.number,
            style: const TextStyle(color: Colors.white),
            decoration: const InputDecoration(
                enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: Colors.cyan)),
                focusedBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: Colors.cyan))),
          ),
          actions: [
            TextButton(
                onPressed: () {
                  _connect();
                  Navigator.pop(ctx);
                },
                child: const Text("Připojit",
                    style: TextStyle(color: Colors.cyan))),
          ],
        ),
      );
}

class GlassContainer extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final bool isActive;
  final EdgeInsetsGeometry? padding;

  const GlassContainer(
      {super.key,
      required this.child,
      this.borderRadius = 8.0,
      this.isActive = false,
      this.padding});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          color: isActive
              ? const Color.fromARGB(255, 29, 109, 46).withOpacity(0.4)
              : Colors.white.withOpacity(0.00),
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(
              color: isActive
                  ? const Color.fromARGB(255, 3, 247, 15).withOpacity(0.8)
                  : Colors.white.withOpacity(0.19),
              width: isActive ? 2 : 1),
        ),
        child: child,
      ),
    );
  }
}
