# Askaria Mobile (AskaSound)

Application Android Flutter pour écouter sa bibliothèque musicale depuis un
serveur **Askariserver**. Elle gère le streaming, le téléchargement hors ligne,
la file d'attente, les playlists et la mise à jour automatique de l'APK.

- Package : `com.mixypunk.askasound`
- Serveur par défaut : `https://askaria-music.duckdns.org` (modifiable à la connexion)
- Version : voir `pubspec.yaml` (`1.0.x+y`)

## Fonctionnalités

- **Streaming** avec qualité adaptative (Wi-Fi / mobile / autre réseau).
- **Téléchargement hors ligne** des titres et playlists :
  - reprise automatique après coupure réseau (`Range` HTTP, fichier `.part` conservé) ;
  - contrôle de l'espace disque libre avant téléchargement ;
  - progression en temps réel et annulation depuis l'écran Hors-ligne ou le menu d'un titre ;
  - un téléchargement partiel n'est jamais présenté comme terminé.
- **Lecteur** : file d'attente réordonnable, aléatoire cohérent (Précédent revient au titre réellement joué), répétition, crossfade, égaliseur, paroles.
- **Askaria Connect** : contrôle d'un PC ou d'une TV sur le réseau local ; quand un appareil est connecté, le lecteur et le mini-player affichent le titre, la pochette, la progression et l'état de lecture réels de l'appareil piloté, et les paroles du morceau distant sont chargées et synchronisées (retour automatique au lecteur local à la déconnexion).
- **Bibliothèque** : albums, artistes, playlists, recherche, statistiques d'écoute.
- **Caches bornés** : JSON (50 Mo / 14 jours) et images (250 Mo / 800 fichiers, éviction LRU) ; les pochettes hors ligne sont épinglées et purgées à la déconnexion.
- **Mise à jour automatique** de l'APK avec vérification SHA-256 de la release GitHub.
- **Divers** : thème clair/sombre, appairage TV par code, widget, mode hors ligne explicite.

## Architecture

```
lib/
  main.dart                 # thème, routes, bootstrap
  models/                   # Song, Album, Artist, Playlist
  providers/                # player, downloads, connexion, thème
  screens/                  # écrans (onglets, lecteur, réglages…)
  services/
    api_service.dart        # façade HTTP + état de session
    api/                    # extensions par domaine (music, playlists, media, offline…)
    api_cache_service.dart  # cache JSON borné
    update_service.dart     # auto-update APK + SHA-256
  widgets/                  # composants partagés (artwork, tuiles, lecteur…)
test/                       # tests unitaires (`flutter test`)
analysis_options.yaml       # règles `flutter_lints` utilisées par la CI
```

Les fichiers `lib/services/api/*.dart` sont des `part` de `api_service.dart` :
ils partagent les imports et l'état de session (`_baseUrl`, `_accessToken`).

## Développement

Prérequis : Flutter **3.29+**, Android SDK, un appareil ou émulateur.

```bash
flutter pub get
flutter analyze --no-fatal-infos
flutter test
flutter run
```

Build release :

```bash
flutter build apk --release
```

La signature release est fournie par la CI (secrets GitHub) ; en local, le build
utilise la configuration Android par défaut.

## Hors ligne — détails

- Les fichiers audio vont dans `<documents>/offline/<hash>.<ext>`.
- Les téléchargements en cours utilisent `<hash>.<ext>.part` : conservé pour la
  reprise après coupure, supprimé sur annulation volontaire, purgé après 7 jours
  sans reprise.
- Les métadonnées (`<hash>.meta.json`) sont écrites de façon atomique.
- Les pochettes nécessaires hors ligne sont mises en cache dans `offline_art/`
  et ne sont pas évincées par le nettoyage du cache visuel.

## Limites connues

- Le téléchargement ne continue pas si l'application est tuée (pas de service
  Android de téléchargement en arrière-plan).
- L'APK doit être publié via une release GitHub pour que l'auto-update le voie.
