# pk-book-daily-acq

Usługa dla działów gromadzenia. Skrypt codziennie pobiera z Biblioteki Narodowej zrzut książek z Połączonych Katalogów ([bibs-ksiazka.marc](https://data.bn.org.pl/db/networks/bibs-ksiazka.marc)), przetwarza go i ładuje do instancji Koha. W Koha można rekordy przeglądać, filtrować i zaznaczać pod kątem zakupów.

Projekt jest w przygotowaniu.

## Przetwarzanie

1. **Odsianie błędnych rekordów**: rekordów z polami o etykietach innych niż trzy cyfry oraz rekordów o uszkodzonej strukturze.
2. **Porównanie z Koha**: które rekordy są nowe, a których nie ma już w pliku (te oznaczamy jako skasowane).
3. **Posiadacze**: z pól 852 ustalamy, które instytucje mają egzemplarze danej książki.
4. **Dodanie nowych rekordów do Koha**: bez pól 852, za to z polami dodatkowymi (do ustalenia).
5. **Aktualizacja informacji o posiadaczach w Koha** (do ustalenia).

Plik jest przetwarzany równolegle, przez tyle procesów, ile jest procesorów. Skrypt będzie uruchamiany codziennie z crona.

Na razie działają kroki 1–3. Dopóki nie ma Koha, krok 2 porównuje wynik z ostatnim kompletnym przebiegiem.

## Uruchamianie

```sh
./pk-book-daily-acq.pl                 # pobranie zrzutu i przetworzenie
./pk-book-daily-acq.pl --local         # zrzut już pobrany do dane/RRRR-MM-DD/
./pk-book-daily-acq.pl --local --data 2026-12-15   # przebieg za wskazany dzień
./pk-book-daily-acq.pl --plik X.marc   # dowolny plik ISO 2709
./pk-book-daily-acq.pl --local --limit 20000   # próba, wyniki w RRRR-MM-DD-proba
prove t/                               # testy
```

| Opcja | Znaczenie |
|---|---|
| `--local` | zrzut z `dane/RRRR-MM-DD/` (także spakowany `.zst`) zamiast pobierania |
| `--data RRRR-MM-DD` | data zrzutu i przebiegu (domyślnie dzisiaj) |
| `--plik ŚCIEŻKA` | gotowy plik ISO 2709 (nie jest pakowany ani usuwany) |
| `--limit N` | najwyżej N rekordów; próba bez porównania z poprzednim przebiegiem |
| `--procesy N` | liczba procesów (domyślnie: liczba rdzeni) |
| `--trzymaj N` | z ilu ostatnich dni zostają zrzuty i wyniki (2; 0: bez usuwania) |

Pełny przebieg (4,26 mln rekordów, 8 procesów) trwa około 3 minut, a pobranie zrzutu około 15 minut. Zrzut jest pobierany do `dane/RRRR-MM-DD/`, a po przetworzeniu pakowany przez `zstd`. Wyniki są w `wyniki/RRRR-MM-DD/`. Zrzuty i wyniki starsze niż 2 dni są usuwane. Pliki TSV są potrzebne, dopóki krok 2 porównuje z poprzednim przebiegiem, a nie z Koha. Nie można uruchomić dwóch przebiegów naraz (blokada `wyniki/.lock`).

Wymagania: Perl 5.36 lub nowszy, `IO::Socket::SSL` (pobieranie przez HTTPS), GNU `sort` i `zstd`.

### Pliki wynikowe

Wszystkie pliki TSV są bez nagłówka (poza `instytucje.tsv`) i posortowane bajtowo po identyfikatorze (001).

| Plik | Zawartość |
|---|---|
| `rekordy.tsv` | poprawne rekordy: id, 005, instytucje z egzemplarzami (`\|`), instytucja:biblioteka (`\|`) |
| `odrzucone.tsv` | krok 1: id, przyczyna, szczegóły (niewidoczne znaki jako `<0A>`) |
| `instytucje.tsv` | przyrostek, instytucja, rekordy w katalogu instytucji, rekordy z egzemplarzami, egzemplarze |
| `egzemplarze-bez-8.tsv` | pełne 852 bez `$8`: id, biblioteka |
| `duplikaty.tsv` | powtórzone 001 (zostaje pierwszy rekord) |
| `nowe.tsv`, `usuniete.tsv` | krok 2: wiersze z `rekordy.tsv` dzisiejszego lub poprzedniego przebiegu |
| `zmienione-005.tsv` | id, poprzednie 005, nowe 005 |
| `zmienieni-posiadacze.tsv` | id, instytucje dodane, instytucje usunięte |
| `przebieg.log` | komunikaty przebiegu |

Instytucja nieznana z krótkich 852 jest zapisywana jako `?PPPP` (przyrostek).

## Dane

Analiza zrzutu z 16.12.2026 (8,7 GB, 4 259 832 rekordy). Plik jest dostępny tylko bez kompresji.

### Pola 852

W rekordach występują dwa rodzaje pól 852:

| Rodzaj | Podpola | Znaczenie | Przykład |
|---|---|---|---|
| krótkie | `$b $8` | rekord w katalogu instytucji: `$b` to kod instytucji w sieci Alma, `$8` to MMS ID rekordu (`99…`) | `852 $b48OMNIS_UJA$8991017180653905067` |
| pełne | `$8 $j $h $b $p $c $z` | egzemplarz: `$8` to ID zasobu (`22…`, wspólne dla egzemplarzy jednego zasobu), `$b` to biblioteka lub filia w instytucji, `$h` to sygnatura, `$p` to kod kreskowy, `$c` to lokalizacja | `852 $822728325130005067$j0$h200247 I 1$bBJ$p1003663743$cBJ_MAG` |

**Kluczem instytucji są cztery ostatnie cyfry `$8`** (kod instytucji w Almie, np. `5066` to BN, `5067` to UJ). Mają je zarówno ID rekordu w polu krótkim, jak i ID zasobu w polu pełnym. W całym pliku:

- 64 przyrostki odpowiadają 63 instytucjom. Każdy przyrostek należy do jednej instytucji, a jedynie `48OMNIS_LIR` ma dwa (`7891` w polach krótkich, `7909` w egzemplarzach). Dlatego przyrostek trzeba mapować na instytucję na podstawie całego pliku, a nie tylko bieżącego rekordu.
- Kod biblioteki z pełnego `$b` bez przyrostka nie jest jednoznaczny: 36 z 580 kodów występuje w kilku instytucjach (np. `BG`, `01`, `BWF`).
- `48OMNIS_NETWORK` (przyrostek `5606`) to strefa sieciowa. Występuje w prawie każdym rekordzie i nie jest posiadaczem.
- Krótkie pole bez egzemplarzy jest częste (np. BN w 185 tys. rekordów). Instytucja **posiada** książkę tylko wtedy, gdy ma co najmniej jeden egzemplarz, czyli pełne 852 z jej przyrostkiem.
- 126 pełnych pól nie ma `$8` (ani przyrostka).

Liczba instytucji z egzemplarzami w rekordzie:

| Instytucji | Rekordów |
|---|---|
| 0 | 483 610 |
| 1 | 1 806 920 (w tym 673 221 tylko BN) |
| 2 | 529 087 |
| 3–10 | 979 510 |
| ponad 10 | 460 705 |

### Błędne rekordy

W zrzucie z 16.12.2026 nie ma ani jednego rekordu z etykietą inną niż trzy cyfry ani z uszkodzonym katalogiem, długością czy separatorami. Z pola 001 są usuwane białe znaki (spacje, tabulatory, końce linii, twarda spacja); dziś dotyczy to 4 rekordów. Po tym 001 musi mieć postać `b` i same cyfry, inaczej rekord jest odrzucany. Kontrola i tak zostaje, bo takie rekordy pojawiają się w innych zrzutach BN (np. w `bibs-all.marc`, gdy pole przekracza 9999 bajtów).
