# Askaria — application mobile

Client Android (Flutter) du serveur musical **Askaria / Askariserver**.

| Élément | Valeur |
|---|---|
| Dépôt | <https://github.com/Mixypunk/askaria-Music> |
| Package Android | `com.mixypunk.askasound` |
| Code Flutter | [`swingapp/`](swingapp/) |
| CI / releases | [`.github/workflows/build.yml`](.github/workflows/build.yml) |

## Documentation

- [`swingapp/README.md`](swingapp/README.md) — fonctionnalités, architecture, développement.
- [`swingapp/GUIDE_APK.md`](swingapp/GUIDE_APK.md) — installer et mettre à jour l'APK.

## Build rapide

```bash
cd swingapp
flutter pub get
flutter analyze --no-fatal-infos
flutter test
flutter build apk --release
```

L'APK est généré dans `swingapp/build/app/outputs/flutter-apk/app-release.apk`.

## CI

À chaque push (ou PR) sur `main` / `master`, GitHub Actions :

1. analyse le code (`flutter analyze`),
2. exécute les tests unitaires (`flutter test`),
3. construit l'APK signé,
4. publie une release GitHub (l'app se met ensuite à jour toute seule).

## Historique des correctifs

Le journal détaillé des modifications (app mobile, serveur, PC, TV) est tenu dans
[`../CODEBASE_MAP.md`](../CODEBASE_MAP.md).
