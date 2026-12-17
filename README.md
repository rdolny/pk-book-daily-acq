# pk-book-daily-acq

Usługa dla działów gromadzenia. Skrypt codziennie pobiera z Biblioteki Narodowej zrzut książek z Połączonych Katalogów ([bibs-ksiazka.marc](https://data.bn.org.pl/db/networks/bibs-ksiazka.marc)), przetwarza go i ładuje do instancji Koha. W Koha można rekordy przeglądać, filtrować i zaznaczać pod kątem zakupów.

Projekt jest w przygotowaniu.

## Przetwarzanie

1. **Odsianie błędnych rekordów**: rekordów z polami o etykietach innych niż trzy cyfry oraz rekordów o uszkodzonej strukturze.
2. **Porównanie z Koha**: które rekordy są nowe, które się zmieniły, a których nie ma już w pliku (te oznaczamy polem 977).
3. **Posiadacze**: z pól 852 ustalamy, które instytucje mają egzemplarze danej książki.
4. **Dodanie nowych rekordów do Koha**: bez pól 852, za to z polami 976, 978 i 979 (zob. [Ustalenia dla Koha](#ustalenia-dla-koha)).
5. **Aktualizacja rekordów w Koha**: posiadacze (976), stan (977) i zmiany opisu. Posiadacze są zapisani w opisie, więc wszystko to zmiany rekordu bibliograficznego; egzemplarzy w Koha nie ma.

Plik jest przetwarzany równolegle, przez tyle procesów, ile jest procesorów. Skrypt będzie uruchamiany codziennie z crona.

Na razie działają kroki 1–3. Dopóki nie ma Koha, krok 2 porównuje wynik z ostatnim kompletnym przebiegiem.

Z kroku 4 gotowe jest budowanie rekordu dla Koha (funkcja `rekord_koha`), jeszcze bez ładowania (zob. [Rekord dla Koha](#rekord-dla-koha)).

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

### Rekordy, których nie ma w pliku

Porównanie zrzutów z 15.12 i 16.12.2026: z 368 rekordów, których zabrakło w pliku, 367 jest w BN usuniętych (API `bibs.json?id=…&deleted=true` zwraca `"deleted": true`):

- 172: scalenie duplikatów; egzemplarze (te same kody kreskowe i ID zasobów) są dziś w innym rekordzie,
- 178: rekord bez egzemplarzy (w 13 MMS ID instytucji przeszło do innego rekordu, czyli też scalenie),
- 17: rekord usunięty razem z egzemplarzami, których nie ma w żadnym innym rekordzie.

Jeden rekord istnieje w BN dalej, ale stracił rodzaj „książka” i wypadł z pliku. W drugą stronę: 59 z 543 nowych rekordów ma daty utworzenia sprzed lat, więc najpewniej weszły do pliku po zmianie rodzaju.

## Ustalenia dla Koha

Rekordy nie są usuwane z Koha. Zostają, żeby w interfejsie bibliotekarza było widać, co i kiedy zniknęło z PK.

| Pole | Podpola | Kiedy jest |
|---|---|---|
| 976 (powtarzalne) | `$a` kod instytucji z egzemplarzami (np. `48OMNIS_UJA`), jedno pole na instytucję | gdy rekord ma posiadaczy |
| 977 (niepowtarzalne) | `$a` stan: `usunięty w BN` albo `poza plikiem książek`; `$d` data zmiany stanu (RRRR-MM-DD); `$s` 001 rekordu, z którym scalono | tylko gdy rekordu nie ma w pliku; brak pola oznacza rekord aktywny |
| 978 (niepowtarzalne) | `$a` data dodania rekordu do Koha (RRRR-MM-DD) | w rekordach dodanych po pierwszym załadowaniu |
| 979 (niepowtarzalne) | `$a` data utworzenia rekordu w BN z 008/00-05, z wiekiem (RRRR-MM-DD) | gdy 008/00-05 to poprawna data |

- 977 przechowuje tylko obecny stan, bez historii. Gdy rekord wraca do pliku, pole 977 jest usuwane, a 978 zostaje bez zmian.
- Rekord oznaczony polem 977 zachowuje pola 976 z ostatniego przebiegu, w którym był w pliku (ostatni znany stan posiadaczy).
- 979: rok `rr` z 008/00-05 od `00` do dwóch ostatnich cyfr bieżącego roku daje `20rr` (data nie może być późniejsza niż dzień przebiegu), a od `80` do `99` daje `19rr`. Pozostałe lata (dziś `27`–`79`), daty nieistniejące (np. 31 lutego) i wartości z niecyframi są błędne: pole nie jest dodawane. W zrzucie z 16.12.2026 dotyczy to ok. 3,5 tys. rekordów (0,08%).
- Stan „usunięty w BN” albo „poza plikiem książek” ustala zapytanie do API BN.
- Etykiety 976–979 nie występują w danych PK (BN używa 902, 920, 924 i 950) ani w domyślnym frameworku Koha (942, 952, 999).
- Wszystkie cztery pola trzeba dodać do frameworku MARC i do mapowań Elasticsearch (`mappings.yaml`) przed pierwszym załadowaniem: `976$a` wyszukiwane i fasetowane, `977$a` wyszukiwane i fasetowane, `977$d` i `978$a` jako daty (zakresy, sortowanie), `979$a` jako data z fasetą, `977$s` wyszukiwane. Pola nie są widoczne w OPAC.

### Posiadacze w opisie, nie jako egzemplarze

Posiadacze są zapisani w polu 976 rekordu bibliograficznego, a nie jako egzemplarze Koha (jeden na instytucję). Powody:

- skala: egzemplarzy byłoby 15,7 mln (średnio 3,7 na rekord), a w opisie nie ma ich wcale; pierwsze załadowanie i reindeksacja są szybsze,
- jeden mechanizm aktualizacji: zmiana posiadaczy to zwykła zmiana rekordu (`ModBiblio`), tak jak zmiana pól 977–979, w jednej transakcji ze stanem w `pk_stan`,
- kody instytucji zostają takie jak w PK; `branchcode` w Koha ma najwyżej 10 znaków, a kody PK do 15,
- nic nie udaje egzemplarzy do wypożyczenia (dostępność, rezerwacje).

Koszt tego wyboru: nie działają wbudowane narzędzia egzemplarzowe Koha („Ogranicz do biblioteki”, wyszukiwanie egzemplarzy, raporty po `homebranch`). Filtrowanie odbywa się przez wyszukiwanie i fasetę na `976$a`, skonfigurowane w `mappings.yaml`.

Liczba posiadaczy nie jest ani zapisywana, ani indeksowana.

### Słownik instytucji: wartości autoryzowane PK_INST

Nazwy instytucji są w kategorii wartości autoryzowanych `PK_INST`, powiązanej z `976$a` we frameworku: kod wartości to kod instytucji z PK, opis to nazwa. Kody PK mieszczą się bez skracania (`authorised_value` ma do 80 znaków). Tabela `branches` się do tego nie nadaje: `branchcode` ma najwyżej 10 znaków, a każdy wpis byłby dla Koha prawdziwą biblioteką (logowanie, czytelnicy, reguły wypożyczeń).

**Utworzenie** (przed pierwszym załadowaniem):

1. Kategoria `PK_INST` w Koha (*Administracja → Wartości autoryzowane*).
2. Wartości: wszystkie instytucje z krótkich 852 w pliku (lista jak w `instytucje.tsv`), bez `48OMNIS_NETWORK`. W danych PK nie ma nazw, więc opis bibliotekarski i opis OPAC dostają na początek kod, a nazwy uzupełnia bibliotekarz.
3. Powiązanie `976$a` z `PK_INST` we frameworku MARC.

**Utrzymanie** (codziennie, w skrypcie):

- Instytucja, której nie ma jeszcze w `PK_INST`, jest dopisywana z kodem jako tymczasową nazwą. Skrypt zgłasza ją w podsumowaniu przebiegu, żeby bibliotekarz uzupełnił nazwę.
- Skrypt nigdy nie zmienia opisów istniejących wartości; nazwy poprawia się ręcznie w Koha.
- Instytucja, która zniknęła z pliku, zostaje w `PK_INST`, bo jej kod może być w polach 976 rekordów oznaczonych polem 977 (ostatni znany stan). Skrypt tylko to zgłasza.
- Wartość z `PK_INST` usuwa się ręcznie i tylko wtedy, gdy żaden rekord nie ma jej w 976.

Do sprawdzenia w docelowej wersji Koha: czy faseta Elasticsearch na `976$a` pokazuje opis wartości autoryzowanej, czy kod. Jeśli kod, skrypt zapisze w `976$b` nazwę z `PK_INST` i faseta będzie na `976$b`. Wtedy zmiana nazwy w `PK_INST` wymaga aktualizacji rekordów z tym kodem: skrypt porówna nazwy z tymi z poprzedniego przebiegu i zaktualizuje rekordy, w których się zmieniły.

### Rekord dla Koha

Rekord ładowany do Koha powstaje z rekordu PK tak:

- usuwane są wszystkie pola 852 oraz pola 976–979, gdyby były w danych PK,
- dochodzą pola 976 (po jednym na instytucję z egzemplarzami, w kolejności alfabetycznej kodów) i 979 (gdy 008/00-05 to poprawna data),
- pola 977 i 978 zależą od stanu w Koha, więc dopisuje je ładowanie,
- nowe pola trafiają w kolejności etykiet, pozostałe pola i ich treść zostają bez zmian, lider zachowuje pozycje 05–11 i 17–23 (długość i adres bazowy są przeliczane).

Instytucja o przyrostku `$8`, którego nie ma w mapie przyrostków z całego pliku, nie trafia do 976, tylko jest zgłaszana.

Pole 942$c (typ egzemplarza Koha) nie jest wypełniane. Rekordy nie mają egzemplarzy, więc 942$c nie wpływa na nic poza fasetą typu, a ta przy samych książkach nic nie daje. Typ dokumentu w widoku rekordu Koha wylicza z lidera (pozycje 06–07) w arkuszach XSLT (`MARC21slim2intranetDetail.xsl`, `MARC21slim2OPACDetail.xsl` i pliki *Results*), a Elasticsearch indeksuje lider/06 jako `rtype` i lider/07 jako `bib-level`. W próbce zrzutu 99,8% rekordów ma w liderze `am`.

Sprawdzenie na 300 tys. rekordów z 16.12.2026: wszystkie dają się wczytać przez `MARC::Record` bez ostrzeżeń, zbiór 976 zgadza się z kolumną instytucji w `rekordy.tsv`, rekordy są o 30% mniejsze, 979 brakuje w 0,1%.
