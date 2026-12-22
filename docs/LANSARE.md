# Cum se lansează NewsRO

Totul se face din GitHub, fără Mac și fără PC. Nimic nu devine public până la pasul 4.

## 1. Cheile de actualizare (o singură dată, gratuit)

Aplicațiile acceptă doar actualizări semnate cu cheia ta. Fără chei, lansarea se oprește cu un mesaj.
Păstrează o copie a ambelor chei private într-un manager de parole: dacă se pierd, aplicațiile deja
instalate nu se mai pot actualiza singure. GitHub nu le mai arată după ce le salvezi.

| Unde (Settings › Secrets and variables › Actions) | Nume | Ce este |
|---|---|---|
| StiriRo, secret | `MAC_UPDATE_PRIVATE_KEY` | 32 de octeți în base64: `openssl rand -base64 32` |
| NewsRO-Windows, secret | `WINDOWS_UPDATE_PRIVATE_KEY` | fișierul privat din `cargo tauri signer generate --password ""` |
| NewsRO-Windows, variabilă | `WINDOWS_UPDATE_PUBLIC_KEY` | fișierul `.pub` creat odată cu el |

## 2. Semnarea (opțional, cu plată)

Fără semnare aplicațiile merg, dar Mac și Windows afișează un avertisment la prima deschidere.

**Mac**, cu un cont Apple Developer (99 $ pe an). Secrete în StiriRo:

- `MAC_CERTIFICATE_P12` și `MAC_CERTIFICATE_PASSWORD`: certificatul „Developer ID Application”, exportat .p12, în base64
- `MAC_NOTARY_KEY_P8`, `MAC_NOTARY_KEY_ID`, `MAC_NOTARY_ISSUER_ID`: o cheie App Store Connect API

**Windows**, cu un certificat OV. Secrete în NewsRO-Windows:

- `WINDOWS_CERTIFICATE_PFX` (în base64) și `WINDOWS_CERTIFICATE_PASSWORD`

Multe certificate OV se dau acum doar pe un dispozitiv fizic sau în cloud-ul emitentului, nu ca fișier.
Cu unul de acest fel, pasul de semnare din `release-windows.yml` trebuie adaptat. Întreabă înainte de cumpărare.

După semnare, șterge secțiunea „Prima deschidere” din `site/index.html`.

## 3. Pregătirea unei versiuni

- StiriRo: Actions › **Release Mac** › Run workflow › versiunea, de exemplu `1.0`
- NewsRO-Windows: Actions › **Release Windows** › Run workflow › versiunea, de exemplu `1.0.0`

Fiecare creează o **ciornă** în Releases, pe care o vezi doar tu. Descarcă fișierul din ea și încearcă-l.

## 4. Publicarea

1. În fiecare ciornă, scrie ce e nou și apasă **Publish release**. Din acel moment oricine o poate descărca, iar
   cei care au deja aplicația primesc actualizarea. Lasă bifat „Set as the latest release”.
2. Prima dată: Settings › Pages › Source: **GitHub Actions**, apoi Actions › **Download page** › Run workflow.

## Dacă o versiune are o problemă

Publică repede una nouă, cu număr mai mare. Aplicațiile nu se întorc singure la o versiune veche.
