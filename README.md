# Jutrznia CarPlay

Aplikacja iOS + codzienny generator audio (z `brewiarz.pl`) do odmawiania Jutrzni w samochodzie przez **Apple CarPlay** — bez potrzeby uzyskiwania uprawnienia CarPlay od Apple.

## Jak działa wyświetlanie tekstu w CarPlay?
1. **Dynamiczna okładka + metadane (`MPNowPlayingInfoCenter`)**: co werset aplikacja generuje w locie kontrastową grafikę (`UIImage`) z bieżącą strofą i aktualizuje ekran **Teraz odtwarzane** w CarPlay. Działa w każdym aucie z CarPlay.
2. **CarPlay Live Activity (iOS 26+)**: `JutrzniaWidgetExtension` (z `.supplementalActivityFamilies([.small])`) wyświetla bieżący werset bezpośrednio na dashboardzie CarPlay obok mapy.
3. **Przyciski z kierownicy + Siri**: przeskakiwanie między strofami z kierownicy oraz skrót głosowy „Odtwórz Jutrznię”.

---

## Szybki start — test na darmowym koncie ElevenLabs (1 Jutrznia)

### Krok 1: Skonfiguruj klucz API ElevenLabs
```bash
cd generator
cp .env.example .env
```
Otwórz `generator/.env` i wpisz swój klucz `ELEVENLABS_API_KEY`.
- `ELEVENLABS_MODEL=eleven_flash_v2_5` zużywa ok. **3 500 kredytów** na 1 Jutrznię (w planie Free 10 000 kredytów starczy na ~3 Jutrznie).
- `ELEVENLABS_MODEL=eleven_multilingual_v2` zużywa ok. **7 000 kredytów** na 1 Jutrznię (najwyższa jakość, 1 pełna Jutrznia w planie Free).

### Krok 2: Wygeneruj dzisiejszą Jutrznię
Najpierw możesz zrobić darmowy podgląd kosztów (`--dry-run`):
```bash
python3 generator/generate.py --dry-run
```
A następnie wygenerować właściwe pliki `today.mp3` i `today.json`:
```bash
python3 generator/generate.py
```
Wygenerowane klocki audio zapisują się w `generator/cache/segments/` (po `sha256` tekstu), więc powtarzające się wersety i psalmy nie będą już generowane drugi raz.

### Krok 3: Wrzuć pliki do aplikacji iOS i odpal w Xcode / TestFlight
Na potrzeby pierwszego testu (bez stawiania hostingu) skopiuj wygenerowane pliki prosto do zasobów aplikacji:
```bash
cp generator/output/today.json generator/output/today.mp3 ios/JutrzniaCarPlay/Resources/
```
*(Opcjonalnie: gdy później podepniesz GitHub Actions + GitHub Pages lub Cloudflare R2, wystarczy wpisać adres URL w Ustawieniach aplikacji na iPhonie — apka pobierze i zapamięta pliki offline).*

Następnie:
1. Otwórz `ios/JutrzniaCarPlay.xcodeproj` w Xcode (jeśli dodałeś pliki `today.json` i `today.mp3` do `Resources/`, upewnij się w Xcode lub przez `cd ios && xcodegen generate`, że są w *Copy Bundle Resources*).
2. W obu targetach (`JutrzniaCarPlay` i `JutrzniaWidgetExtension`) ustaw swój **Development Team** (konto Apple Developer) oraz unikalny Bundle Identifier (np. `pl.twojanazwa.jutrznia` i `pl.twojanazwa.jutrznia.widget`).
3. Zbuduj na iPhone po kablu albo wybierz **Product → Archive → Distribute App → TestFlight Internal**.
