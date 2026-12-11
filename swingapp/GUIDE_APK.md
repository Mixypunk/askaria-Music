# Guide — installer et mettre à jour Askaria

L'APK est publié automatiquement par GitHub Actions à chaque build.

- Releases : <https://github.com/Mixypunk/askaria-Music/releases>
- Dernière version = release marquée **Latest**

## 1. Installer l'application

1. Sur le téléphone, ouvrir la page des releases :
   <https://github.com/Mixypunk/askaria-Music/releases/latest>
2. Télécharger le fichier `AskaSound-vX.Y.Z.apk`.
3. Ouvrir le fichier téléchargé → **Installer**.
4. Si Android le demande, autoriser l'installation depuis cette source
   (Paramètres → Applications → Accès spéciaux → Installer des applis inconnues).

## 2. Première connexion

1. Lancer l'application.
2. Saisir l'adresse du serveur (par défaut `https://askaria-music.duckdns.org`).
   - en local, par exemple `http://192.168.1.253:7777` ;
   - l'adresse doit inclure `http://` ou `https://`, sans `/` final.
3. Se connecter avec l'identifiant et le mot de passe du compte Askaria.
4. (Optionnel) Appairer la TV depuis **Réglages → Connecter la TV**.

## 3. Mises à jour

L'application vérifie elle-même les nouvelles releases et propose l'installation :

- **Réglages → Vérifier maintenant** pour forcer la vérification ;
- l'APK téléchargé est vérifié (taille, magic bytes ZIP, SHA-256 de la release)
  avant d'être proposé à l'installation ;
- en cas d'échec de vérification, le fichier est supprimé et rien n'est installé.

## 4. Dépannage

| Problème | Solution |
|---|---|
| « Serveur injoignable » | Vérifier l'adresse (http/https, port) et que le téléphone est sur le même réseau ou connecté au VPN. |
| « Téléchargement non autorisé » | Le compte n'a pas la permission de télécharger ; la demander côté serveur. |
| Téléchargement interrompu | Relancer : la reprise continue avec le fichier `.part` (jusqu'à 7 jours). |
| Espace insuffisant | L'app refuse un téléchargement qui dépasserait l'espace libre (marge de 20 Mo). Libérer de la place ou supprimer des titres hors ligne. |
| L'app ne se met pas à jour | Vérifier que la release GitHub est bien marquée **Latest** et que l'app a accès à Internet. |
| Pochette manquante hors ligne | Re-télécharger le titre : la pochette est mise en cache au moment du téléchargement. |

## 5. Build manuel (développeurs)

Voir [`README.md`](README.md). En résumé, depuis ce dossier :

```bash
flutter pub get
flutter build apk --release
```

L'APK signé de la CI se trouve dans les artefacts de l'onglet **Actions**.
