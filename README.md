# pk-book-daily-acq

Usługa dla działów gromadzenia. Skrypt codziennie pobiera z Biblioteki Narodowej zrzut książek z Połączonych Katalogów ([bibs-ksiazka.marc](https://data.bn.org.pl/db/networks/bibs-ksiazka.marc)), przetwarza go i ładuje do instancji Koha. W Koha można rekordy przeglądać, filtrować i zaznaczać pod kątem zakupów.

Projekt jest w przygotowaniu.

## Przetwarzanie

1. **Odsianie błędnych rekordów**: rekordów z polami o etykietach innych niż trzy cyfry oraz rekordów o uszkodzonej strukturze.
2. **Porównanie z Koha**: które rekordy są nowe, które się zmieniły, a których nie ma już w pliku (te oznaczamy polem 977).
3. **Posiadacze**: z pól 852 ustalamy, które instytucje mają egzemplarze danej książki.
4. **Dodanie nowych rekordów do Koha**: bez pól 852, za to z polami 976, 978 i 979 (zob. [Ustalenia dla Koha](#ustalenia-dla-koha)).
5. **Aktualizacja rekordów w Koha**: posiadacze (976), stan (977) i zmiany opisu. Posiadacze są zapisani w opisie, więc wszystko to zmiany rekordu bibliograficznego; egzemplarzy w Koha nie ma.

Plik jest przetwarzany równolegle, przez tyle procesów, ile jest procesorów. Całość uruchamia codziennie cron (zob. [Codzienny przebieg z crona](#codzienny-przebieg-z-crona)).

`pk-book-daily-acq.pl` pobiera zrzut, odsiewa błędne rekordy (krok 1) i ustala z pól 852 mapę przyrostek → instytucja (krok 3, `instytucje.tsv`). Kroki 2, 4 i 5 wykonuje `koha/aktualizuj.pl`: porównuje zrzut ze stanem zapisanym w Koha (`pk_stan`) i zapisuje zmiany (zob. [Codzienna aktualizacja](#codzienna-aktualizacja)). Katalog zasila na początku jednorazowo `koha/zaladuj.pl` (zob. [Pierwsze załadowanie](#pierwsze-załadowanie)).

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
| `--limit N` | najwyżej N rekordów; próba, wyniki w `RRRR-MM-DD-proba` (bez `.kompletny`) |
| `--procesy N` | liczba procesów (domyślnie: liczba rdzeni) |
| `--trzymaj N` | z ilu ostatnich dni zostają zrzuty i wyniki (2; 0: bez usuwania) |

Pełny przebieg (4,26 mln rekordów, 8 procesów) trwa około 2,5 minuty, a pobranie zrzutu od 4 do 15 minut. Zrzut jest pobierany do `dane/RRRR-MM-DD/`, a po przetworzeniu pakowany przez `zstd`. Wyniki są w `wyniki/RRRR-MM-DD/`. Zrzuty i wyniki starsze niż 2 dni (licząc od dziś) są usuwane; poprzedni zrzut jest potrzebny `koha/aktualizuj.pl` do wykrywania scaleń. Nie można uruchomić dwóch przebiegów naraz (blokada `wyniki/.lock`).

Wymagania: Perl 5.36 lub nowszy, `IO::Socket::SSL` (pobieranie przez HTTPS), GNU `sort` i `zstd`.

### Pliki wynikowe

Pliki TSV są bez nagłówka (poza `instytucje.tsv`) i posortowane bajtowo po identyfikatorze (001).

| Plik | Zawartość |
|---|---|
| `instytucje.tsv` | przyrostek, instytucja, rekordy w katalogu instytucji, rekordy z egzemplarzami, egzemplarze; czyta go `koha/aktualizuj.pl` |
| `odrzucone.tsv` | krok 1: id, przyczyna, szczegóły (niewidoczne znaki jako `<0A>`) |
| `egzemplarze-bez-8.tsv` | pełne 852 bez `$8`: id, biblioteka |
| `duplikaty.tsv` | powtórzone 001 |
| `przebieg.log` | komunikaty przebiegu: liczby rekordów, odrzuconych, bez posiadaczy, powtórzonych 001, ostrzeżenia o przyrostkach |
| `.kompletny` | znacznik pełnego przebiegu; bez niego `koha/aktualizuj.pl` nie ruszy |

Do 18.12.2026 skrypt zapisywał też `rekordy.tsv` (690 MB dziennie) i porównanie z poprzednim przebiegiem (`nowe.tsv`, `usuniete.tsv`, `zmienione-005.tsv`, `zmienieni-posiadacze.tsv`). Porównanie robi teraz `koha/aktualizuj.pl` względem `pk_stan`.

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

Odrzucane są też rekordy ze znakami sterującymi niedozwolonymi w XML 1.0 (0x00–0x08, 0x0B, 0x0C, 0x0E–0x1D, a w polach kontrolnych 00X także 0x1F). Koha zapisuje rekord jako MARCXML i takiego zapisu nie potrafi potem odczytać ani do indeksu, ani do wyświetlenia. W zrzucie z 16.12.2026 dotyczy to 1 rekordu (`b1000000702783`: znak 0x0E zamiast kodu podpola w polu 700).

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
| 975 (powtarzalne) | `$a` kod instytucji katalogującej z 040$a: część przed pierwszym ukośnikiem (`KR U/75MCh` → `KR U`, `KR 282` bez zmian), bez skrajnych spacji i powtórzeń, jedno pole na kod; 040 zostaje bez zmian | gdy rekord ma 040$a |
| 976 (powtarzalne) | `$a` kod instytucji z egzemplarzami (np. `48OMNIS_UJA`), jedno pole na instytucję; `$d` instytucja bez `48` i data nabycia, z podkreśleniami (np. `OMNIS_UJA_2026_12_22`) | gdy rekord ma posiadaczy; `$d` tylko przy nabyciach od wprowadzenia podpola (zob. [Daty nabycia](#daty-nabycia-976d)) |
| 977 (niepowtarzalne) | `$a` stan: `usunięty w BN` albo `poza plikiem książek`; `$d` data zmiany stanu (RRRR-MM-DD); `$s` 001 rekordu, z którym scalono | tylko gdy rekordu nie ma w pliku; brak pola oznacza rekord aktywny |
| 978 (niepowtarzalne) | `$a` data dodania rekordu do Koha (RRRR-MM-DD) | w rekordach dodanych po pierwszym załadowaniu |
| 979 (niepowtarzalne) | `$a` data utworzenia rekordu w BN z 008/00-05, z wiekiem (RRRR-MM-DD) | gdy 008/00-05 to poprawna data |

- 977 przechowuje tylko obecny stan, bez historii. Gdy rekord wraca do pliku, pole 977 jest usuwane, a 978 zostaje bez zmian.
- Rekord oznaczony polem 977 zachowuje pola 976 z ostatniego przebiegu, w którym był w pliku (ostatni znany stan posiadaczy).
- 979: rok `rr` z 008/00-05 od `00` do dwóch ostatnich cyfr bieżącego roku daje `20rr` (data nie może być późniejsza niż dzień przebiegu), a od `80` do `99` daje `19rr`. Pozostałe lata (dziś `27`–`79`), daty nieistniejące (np. 31 lutego) i wartości z niecyframi są błędne: pole nie jest dodawane. W zrzucie z 16.12.2026 dotyczy to ok. 3,5 tys. rekordów (0,08%).
- Stan „usunięty w BN” albo „poza plikiem książek” ustala zapytanie do API BN.
- Etykiety 975–979 nie występują w danych PK (w zrzucie z 16.12.2026 z 9XX są tylko 902, 920, 924 i 950) ani w domyślnym frameworku Koha (942, 952, 999).
- Wszystkie pięć pól trzeba dodać do frameworku MARC i do mapowań Elasticsearch (`mappings.yaml`) przed pierwszym załadowaniem: `975$a` w fasecie `code-institution` (zamiast domyślnego `040ac`), `976$a` wyszukiwane i fasetowane, `977$a` wyszukiwane i fasetowane, `977$d` i `978$a` jako daty z fasetą (zakresy, sortowanie), `979$a` jako data z fasetą na pełnej dacie i na roku (zob. [Konfiguracja Koha](#konfiguracja-koha)), `977$s` wyszukiwane. Podpola są ukryte w widoku rekordu w OPAC, ale wyszukiwanie i fasety działają także tam.

### Daty nabycia (976$d)

Zrzut nie podaje dat nabycia, więc datą jest dzień zrzutu, w którym instytucja pierwszy raz pojawiła się przy rekordzie. Dat wstecz nie ma: instytucje zapisane przy rekordzie przed wprowadzeniem `$d` (21.12.2026) zostają bez daty.

Szukanie po początku wartości, z `*` na końcu:

| Co | Zapytanie |
|---|---|
| nabytki SGH z grudnia 2026 | `pk-nabycie:OMNIS_WSE_2026_12*` |
| z jednego dnia | `pk-nabycie:OMNIS_WSE_2026_12_22` |
| z całego roku | `pk-nabycie:OMNIS_WSE_2026*` |
| z grudnia, bez tych, które ma UJ | `pk-nabycie:OMNIS_WSE_2026_12* AND NOT pk-instytucja:48OMNIS_UJA` |

- Podkreślenia zamiast myślników są konieczne: na myślnikach Elasticsearch dzieli wartość na słowa i miesza daty różnych instytucji tego samego rekordu.
- Wyników nie da się sortować według daty nabycia w wybranej instytucji; zamiast tego zawęża się je do miesiąca albo dnia.
- Daty są w `pk_stan.nabycia`, bo zmieniony rekord powstaje od nowa ze zrzutu. Suma kontrolna ich nie obejmuje.
- W nowym rekordzie datę dostają wszystkie instytucje. Instytucja, która zniknęła z rekordu i wróciła, dostaje nową datę.
- Nabyciem jest też dar, opracowanie starszych zbiorów i przeniesienie egzemplarzy z innego rekordu przy scaleniu. Gdy do PK dołączy nowa instytucja, datę dostanie cały jej księgozbiór.

Wprowadzenie w działającej instancji (przed najbliższym przebiegiem; bez przebudowy indeksu, bo pola nie ma jeszcze żaden rekord): kroki 3–5 z [Konfiguracji Koha](#konfiguracja-koha) (w kroku 4 tylko dwa pierwsze polecenia), krok 6, a potem:

```
sudo koha-shell katalog -c "perl $PWD/koha/odswiez-mapowania.pl"
```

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
2. Wartości: wszystkie instytucje z krótkich 852 w pliku (lista jak w `instytucje.tsv`, w zrzucie z 16.12.2026 jest ich 62), bez `48OMNIS_NETWORK`. W danych PK nie ma nazw, więc opis bibliotekarski i opis OPAC dostają na początek kod, a nazwy uzupełnia bibliotekarz.
3. Powiązanie `976$a` z `PK_INST` we frameworku MARC.

**Utrzymanie** (codziennie, w skrypcie):

- Instytucja, której nie ma jeszcze w `PK_INST`, jest dopisywana z kodem jako tymczasową nazwą. Skrypt zgłasza ją w podsumowaniu przebiegu, żeby bibliotekarz uzupełnił nazwę.
- Skrypt nigdy nie zmienia opisów istniejących wartości; nazwy poprawia się ręcznie w Koha.
- Instytucja, która zniknęła z pliku, zostaje w `PK_INST`, bo jej kod może być w polach 976 rekordów oznaczonych polem 977 (ostatni znany stan). Skrypt tylko to zgłasza.
- Wartość z `PK_INST` usuwa się ręcznie i tylko wtedy, gdy żaden rekord nie ma jej w 976.

Faseta Elasticsearch na `976$a` pokazuje opis z `PK_INST`, a nie kod: pole wyszukiwania `pk-instytucja` ma ustawioną kategorię wartości autoryzowanych (`authorised_value_category`), a Koha 25.11 bierze wtedy etykiety faset z tej kategorii (`Koha::SearchEngine::Elasticsearch::Search::_convert_facets`). Kod, którego nie ma w `PK_INST`, dostaje w fasecie pustą etykietę, dlatego nowe instytucje trzeba dopisywać do `PK_INST` przed załadowaniem rekordów, które je zawierają.

### Rekord dla Koha

Rekord ładowany do Koha powstaje z rekordu PK tak:

- usuwane są wszystkie pola 852 oraz pola 975–979, gdyby były w danych PK,
- dochodzą pola 975 (kody z 040$a przed ukośnikiem, w kolejności wystąpienia), 976 (po jednym na instytucję z egzemplarzami, w kolejności alfabetycznej kodów) i 979 (gdy 008/00-05 to poprawna data),
- pola 977 i 978 zależą od stanu w Koha, więc dopisuje je ładowanie,
- nowe pola trafiają w kolejności etykiet, pozostałe pola i ich treść zostają bez zmian, lider zachowuje pozycje 05–11 i 17–23 (długość i adres bazowy są przeliczane),
- lider/09 to zawsze `a` (UTF-8): plik PK jest w UTF-8, ale 5 rekordów w zrzucie z 16.12.2026 ma tam spację (MARC-8), a Koha przy zapisie (MARCXML) „konwertuje” takie rekordy z MARC-8 i psuje polskie znaki.

Instytucja o przyrostku `$8`, którego nie ma w mapie przyrostków z całego pliku, nie trafia do 976, tylko jest zgłaszana.

Pole 942$c (typ egzemplarza Koha) nie jest wypełniane. Rekordy nie mają egzemplarzy, więc 942$c nie wpływa na nic poza fasetą typu, a ta przy samych książkach nic nie daje. Typ dokumentu w widoku rekordu Koha wylicza z lidera (pozycje 06–07) w arkuszach XSLT (`MARC21slim2intranetDetail.xsl`, `MARC21slim2OPACDetail.xsl` i pliki *Results*), a Elasticsearch indeksuje lider/06 jako `rtype` i lider/07 jako `bib-level`. W próbce zrzutu 99,8% rekordów ma w liderze `am`.

Sprawdzenie na 300 tys. rekordów z 16.12.2026: wszystkie dają się wczytać przez `MARC::Record` bez ostrzeżeń, zbiór 976 zgadza się z instytucjami z egzemplarzami wyliczonymi w kroku 3, rekordy są o 30% mniejsze, 979 brakuje w 0,1%.

## Konfiguracja Koha

Pliki w katalogu `koha/`:

| Plik | Co robi |
|---|---|
| `framework.sql` | pola 975–979 w domyślnym frameworku MARC; `976$a` powiązane z `PK_INST`; podpola niewidoczne w OPAC, widoczne w interfejsie bibliotekarza i w edytorze (zakładka 9) |
| `pk-inst.pl` | wypisuje SQL zakładający kategorię `PK_INST` i jej wartości z `instytucje.tsv`; istniejących wartości nie zmienia |
| `mapowania-pk.yaml` | pola wyszukiwania Elasticsearch dla 976–979 oraz zmiany pól Koha (`code-institution` na 975a, kolejność faset, etykiety), w formacie `mappings.yaml` (sekcja `zmiany` zastępuje klucze w polach z pliku domyślnego, sekcja `usun` usuwa pola) |
| `scal-mapowania.pl` | dokleja `mapowania-pk.yaml` do domyślnego `mappings.yaml` z instalacji Koha |
| `reset-mapowan.pl` | wczytuje mapowania z pliku wskazanego w `koha-conf.xml` do bazy Koha (uruchamiany przez `koha-shell`) |
| `odswiez-mapowania.pl` | dodaje do istniejącego indeksu pola, które doszły w mapowaniach, bez przebudowy (po `reset-mapowan.pl`) |
| `zaladuj.pl` | pierwsze załadowanie rekordów (zob. [Pierwsze załadowanie](#pierwsze-załadowanie)) |
| `aktualizuj.pl` | codzienna aktualizacja (zob. [Codzienna aktualizacja](#codzienna-aktualizacja)) |
| `wspolne.pl` | części wspólne skryptów ładujących |
| `uzupelnij-scalenia.pl` | jednorazowo: 977$s w rekordach oznaczonych jako usunięte w BN przed wprowadzeniem wykrywania scaleń (`--stary` i `--nowy`: zrzuty sprzed i z dnia oznaczenia; oba muszą być jeszcze w `dane/`) |
| `sprawdz-fasety.pl` | po załadowaniu: liczba dokumentów w indeksie wobec `biblio` (z listą brakujących), najczęstsze wartości faset, pola 975–979 przykładowych rekordów |
| `wyczysc-rekordy.sql` | usuwa wszystkie rekordy i `pk_stan` (tylko instancja testowa) |

Pola wyszukiwania (wszystkie także w OPAC), w kolejności faset:

| Kolejność fasety | Nazwa | Pole | Wyszukiwanie | Faseta | Sortowanie |
|---|---|---|---|---|---|
| 1 | `pk-instytucja` | `976$a` | tak | „PK-Instytucja”, opisy z `PK_INST` | nie |
| 2 | `pk-nabycie` | `976$d` | tak, z `*` na końcu | „PK-nabycie” | nie |
| 3 | `pk-dodano` | `978$a` | tak | „Data dodania do Koha” | tak |
| 4 | `pk-rok-utworzenia` | `979$a`, znaki 0–3 | tak | „Rok utworzenia w BN” | nie |
| 5 | `pk-utworzono` | `979$a` | tak | „Data utworzenia w BN” | tak |
| 6 | `code-institution` (pole Koha, zmienione) | `975$a` | tak | „Twórca” | tak |
| 7 | `date-of-publication` (pole Koha, zmienione) | `008/07-10` | tak | „Rok” | tak |
| 8 | `pk-stan` | `977$a` | tak | „Stan w PK” | nie |
| 9 | `pk-data-stanu` | `977$d` | tak | „Data zmiany stanu w PK” | tak |
| – | `pk-scalono` | `977$s` | tak | nie | nie |

Pozostałe fasety Koha idą dalej (autor, autor korporatywny, `ff658`, `ff990`, biblioteki, typ egzemplarza, temat, gatunek, seria, a na końcu języki). Pole Koha `curriculum` (658a) jest usunięte, bo 658 obejmuje już `ff658`; `date-of-publication` nie ma mapowania UNIMARC. `979$a` ma dwie fasety: na pełnej dacie i na samym roku. Faseta daty pokazuje tylko najliczniejsze wartości (`FacetMaxCount`), więc przy dacie utworzenia w BN, gdzie dni są tysiące, lepiej sprawdza się faseta roku. To samo dotyczy fasety `pk-nabycie`. Faseta `978$a` obejmuje tylko rekordy dodane po pierwszym załadowaniu, bo rekordy z pierwszego załadowania nie mają tego pola.

Typ `date` Koha indeksuje w Elasticsearch jak tekst. Daty RRRR-MM-DD sortują się jednak jak daty, więc zakresy działają na podpolu `.raw`, np. `pk-dodano.raw:[2026-12-01 TO 2026-12-31]`.

Mapowania są w osobnym pliku `mappings.yaml` wskazanym w `koha-conf.xml`, a nie tylko w bazie. Dzięki temu przetrwają „Reset mappings” w Koha. Przy aktualizacji Koha plik trzeba wygenerować od nowa, bo domyślne mapowania mogą się zmienić.

Pliku w `/etc/koha` nie należy poprawiać ręcznie, bo następne `scal-mapowania.pl` nadpisze zmiany. Każdą zmianę (kolejność faset, etykiety, widoczność w OPAC) wprowadza się w `koha/mapowania-pk.yaml`. Pola `pk-*` poprawia się wprost, w polach Koha podaje się zmienione klucze w sekcji `zmiany`, a pola Koha do usunięcia wymienia się w sekcji `usun`. Potem wykonuje się kroki 4–6.

Kolejność (polecenia z sudo uruchamia administrator):

1. Kopia instancji:
   ```
   sudo koha-dump katalog
   ```
2. Kategoria i wartości `PK_INST` (przed frameworkiem, bo framework się do niej odwołuje):
   ```
   perl koha/pk-inst.pl wyniki/RRRR-MM-DD/instytucje.tsv | sudo koha-mysql katalog
   ```
3. Framework:
   ```
   sudo koha-mysql katalog < koha/framework.sql
   ```
4. Plik mapowań i wskazanie go w `koha-conf.xml` (tam jest zakomentowany wiersz `elasticsearch_index_mappings`):
   ```
   perl koha/scal-mapowania.pl > /tmp/pk-mappings.yaml
   sudo install -o root -g katalog-koha -m 640 /tmp/pk-mappings.yaml /etc/koha/sites/katalog/elasticsearch-mappings.yaml
   sudo grep -n elasticsearch_index_mappings /etc/koha/sites/katalog/koha-conf.xml
   sudo sed -i.przed-pk 's|^\s*<!-- <elasticsearch_index_mappings>.*| <elasticsearch_index_mappings>/etc/koha/sites/katalog/elasticsearch-mappings.yaml</elasticsearch_index_mappings>|' /etc/koha/sites/katalog/koha-conf.xml
   sudo grep -n elasticsearch_index_mappings /etc/koha/sites/katalog/koha-conf.xml
   ```
5. Wczytanie mapowań z pliku do bazy (zastępuje całą konfigurację wyszukiwania w Koha):
   ```
   sudo koha-shell katalog -c "perl $PWD/koha/reset-mapowan.pl"
   ```
   Skrypt wypisuje plik mapowań i nazwy pól `pk-*` wczytanych do bazy. `koha-shell` owija polecenie w apostrofy, dlatego zamiast `perl -e '…'` jest osobny plik.
6. Restart, żeby Koha przestała używać starych definicji z pamięci podręcznej:
   ```
   sudo systemctl restart memcached
   sudo koha-plack --restart katalog
   sudo koha-es-indexer --restart katalog
   ```

Indeks Elasticsearch z nowymi mapowaniami powstanie przy przebudowie po pierwszym załadowaniu (`koha-elasticsearch --rebuild -d`).

## Pierwsze załadowanie

Skrypt `koha/zaladuj.pl` działa jako użytkownik instancji (przez `koha-shell`). Każdy z procesów ładujących sam czyta zrzut z `dane/RRRR-MM-DD/` (także spakowany `zstd`) i bierze co N-ty rekord. Pierwsza wersja miała jeden proces rozdzielający rekordy, ale blokował się on na procesie, który akurat zapisywał partię, i przy 4 procesach ładowanie szło w tempie jednego (95 rek./s). Każdy proces:

- buduje rekord dla Koha (bez 852, z 976 i 979), z instytucjami według `wyniki/RRRR-MM-DD/instytucje.tsv`,
- dodaje go przez `AddBiblio` do domyślnego frameworku, bez indeksowania (`skip_record_index`) i bez łączenia z hasłami wzorcowymi (`disable_autolink`),
- zapisuje w tej samej transakcji wiersz tabeli `pk_stan`; transakcja obejmuje partię rekordów (domyślnie 500); gdy partia się nie uda, jest wycofywana i ponawiana rekord po rekordzie, a rekordy z błędem trafiają do dziennika.

| Opcja | Znaczenie |
|---|---|
| `--data RRRR-MM-DD` | zrzut i mapa instytucji z tego dnia (domyślnie ostatni kompletny przebieg) |
| `--procesy N` | procesy ładujące (domyślnie 4) |
| `--partia N` | rekordów w jednej transakcji (domyślnie 500) |
| `--limit N` | tylko N pierwszych rekordów zrzutu |
| `--proba` | bez zapisu do bazy: buduje rekordy i sprawdza, czy `MARC::Record` je wczytuje |

Przed startem skrypt sprawdza, czy Koha jest gotowa: MARC21, wyłączone `CataloguingLog` i `OAI-PMH:AutoUpdateSets`, pola 975–979 w domyślnym frameworku, wszystkie instytucje w `PK_INST`. Jeśli w `biblio` są rekordy spoza `pk_stan`, odmawia ładowania (poza `--proba`).

**Wznawianie.** Po przerwaniu (Ctrl-C, awaria) baza wycofuje niezatwierdzone partie, a kolejne uruchomienie z tą samą datą pomija rekordy, które są już w `pk_stan`. Skrypt odmawia wznowienia z innego zrzutu. Ładowanie z `--limit` też można potem dokończyć uruchomieniem bez limitu.

**Tabela `pk_stan`** (zakłada ją skrypt): `bn_id` (001, klucz), `biblionumber` (unikalny, klucz obcy do `biblio` z `ON DELETE CASCADE`), `suma` (MD5 rekordu dla Koha bez 005, bo 005 Koha nadpisuje czasem zapisu; bez 976$d, 977 i 978), `instytucje` (kody z 976), `stan` (977$a; przy pierwszym załadowaniu pusty), `przebieg` (data zrzutu, z którego pochodzi ostatnia zmiana), `dodano` (978$a; przy pierwszym załadowaniu pusta), `nabycia` (daty do 976$d: `kod=RRRR-MM-DD` rozdzielone `|`). Kolumny `dodano` i `nabycia` w tabeli założonej przed ich wprowadzeniem dodaje `koha/aktualizuj.pl`.

Pole 005 z BN nie zachowuje się w Koha: `ModBiblioMarc` wpisuje tam czas zapisu w Koha.

Kolejność:

1. Kopia: `sudo koha-dump katalog`
2. Usunięcie dotychczasowych rekordów (tylko instancja testowa, usuwa też kaskadowo powiązane rezerwacje, półki, tagi itp.):
   ```
   sudo koha-mysql katalog < koha/wyczysc-rekordy.sql
   ```
3. Próba na części zrzutu, bez zapisu:
   ```
   sudo koha-shell katalog -c "perl $PWD/koha/zaladuj.pl --proba --limit 100000"
   ```
4. Ładowanie na próbę, żeby zmierzyć tempo (dziennik do pliku):
   ```
   sudo koha-shell katalog -c "perl $PWD/koha/zaladuj.pl --limit 20000 --procesy 4" 2>&1 | tee zaladuj.log
   ```
5. Dokończenie (wznawia od miejsca, w którym skończył krok 4); trwa godzinami, więc najlepiej w `tmux` albo `screen`:
   ```
   sudo koha-shell katalog -c "perl $PWD/koha/zaladuj.pl --procesy 6" 2>&1 | tee -a zaladuj.log
   ```
6. Indeks Elasticsearch od nowa, z mapowaniami `pk-*`:
   ```
   sudo koha-elasticsearch --rebuild -d -b -p 8 katalog
   ```

Na czas ładowania można przyspieszyć MariaDB (`innodb_flush_log_at_trx_commit = 2`, większy `innodb_buffer_pool_size`) i potem przywrócić poprzednie ustawienia.

Skrypt sprawdzono lokalnie na zaślepkach Koha (baza, `AddBiblio`, transakcje) z prawdziwym `MARC::Record` i zrzutem z 16.12.2026: równoległe ładowanie, wycofanie partii z błędnym rekordem i ponowienie rekord po rekordzie, wznowienie bez duplikatów, blokady przy rekordach spoza `pk_stan` i przy brakach w `PK_INST`.

## Codzienna aktualizacja

Skrypt `koha/aktualizuj.pl` działa jako użytkownik instancji (przez `koha-shell`), po `pk-book-daily-acq.pl`, który pobiera zrzut i ustala mapę instytucji (`wyniki/RRRR-MM-DD/instytucje.tsv`). Wymaga kompletnego przebiegu i nie ruszy, póki `pk-book-daily-acq.pl` trzyma blokadę `wyniki/.lock`.

1. **PK_INST**: instytucja z mapy, której nie ma w `PK_INST`, jest dopisywana z kodem jako nazwą (wpis `NOWA INSTYTUCJA` w dzienniku). Instytucja, której nie ma w dzisiejszym pliku, zostaje w `PK_INST` i jest tylko zgłaszana.
2. **Zrzut**: procesy czytają zrzut (każdy co N-ty rekord), budują rekord dla Koha i porównują jego sumę z `pk_stan` (partiami, jednym zapytaniem na partię):
   - rekordu nie ma w `pk_stan`: `AddBiblio`, z polem 978 (data zrzutu),
   - suma jest inna albo rekord ma 977 (wrócił do pliku): `ModBiblio` całym nowym rekordem; 978 zostaje (z `pk_stan.dodano`), 977 znika,
   - poza tym rekord zostaje bez zmian.

   Instytucja, której nie było dotąd przy rekordzie, dostaje w 976$d datę zrzutu; wcześniejsze daty zostają. Dziennik podaje liczbę takich nabyć.

   Zapis jak przy pierwszym załadowaniu: partia rekordów i ich wierszy `pk_stan` w jednej transakcji, a po błędzie ponowienie rekord po rekordzie. Po każdej zatwierdzonej partii zmienione rekordy trafiają do indeksu Elasticsearch (bez kolejki zadań Koha).
3. **Rekordy, których nie ma w pliku** (w `pk_stan` bez 977, a w zrzucie ich nie było; rekordy odrzucone w kroku 1 się nie liczą, bo są w pliku): dla każdego skrypt pyta API BN (`bibs.json?id=…&deleted=true`, a potem bez `deleted`). Rekord dostaje 977 z `$a usunięty w BN` albo `$a poza plikiem książek` i `$d` z datą zrzutu; reszta opisu, w tym 976, zostaje. Gdy API rekordu nie zna albo nie odpowiada, rekord zostaje bez zmian (wpis `NIEZNANY STAN`) i jest sprawdzany przy następnym przebiegu.
4. **Scalenia** (`977$s`, tylko rekordy usunięte w BN): skrypt bierze identyfikatory z pól 852 rekordu w poprzednim zrzucie (ostatni w `dane/` sprzed dzisiejszego): `$8` (ID zasobów i MMS ID rekordów w instytucjach) i `$p` (kody kreskowe, razem z przyrostkiem instytucji), bez strefy sieciowej. Potem szuka ich w dzisiejszym zrzucie. `$s` dostaje 001 rekordu, który ma najwięcej wspólnych identyfikatorów; przy remisie, bez trafień albo bez poprzedniego zrzutu `$s` zostaje puste. Dziennik podaje przy każdym 977 wynik, np. `scalony z b0000001027730 (8 z 8 identyfikatorów 852)` albo `bez scalenia (brak 852 instytucji w poprzednim zrzucie)`. Na zrzutach z 16 i 17.12.2026: ze 326 rekordów, których zabrakło, 128 ma jednoznacznie wskazany rekord (w żadnym przypadku nie było remisu; tytuły par się zgadzają), 122 nie miało 852 instytucji, a identyfikatorów 76 nie było w żadnym rekordzie (egzemplarze usunięte razem z rekordem). Oba zrzuty czyta się ok. 1,5 min.

Gdy z pliku zniknęło więcej rekordów niż `--maks-znikniete` (domyślnie 5000; między 15 a 16.12.2026 było ich 368), żaden nie dostaje 977, a skrypt kończy się błędem: to zabezpieczenie przed niepełnym zrzutem. Przy `--limit` ten krok jest pomijany.

Ponowne uruchomienie z tym samym zrzutem nic nie psuje: rekordy już zaktualizowane mają tę samą sumę, a te z 977 nie są sprawdzane ponownie.

| Opcja | Znaczenie |
|---|---|
| `--data RRRR-MM-DD` | zrzut i mapa instytucji z tego dnia (domyślnie ostatni kompletny przebieg); nie starszy niż stan w Koha |
| `--procesy N` | procesy (domyślnie 4) |
| `--partia N` | rekordów w jednym zapytaniu i jednej transakcji (domyślnie 500) |
| `--limit N` | tylko N pierwszych rekordów zrzutu, bez kroku 3 |
| `--maks-znikniete N` | próg zabezpieczenia (domyślnie 5000) |
| `--proba` | bez zapisu: liczy nowe, zmienione i zniknięte rekordy i sprawdza, czy `MARC::Record` wczytuje zmienione; API BN jest pytane, scalenia są ustalane |

Kod wyjścia 1 oznacza błąd (zapis, indeks, proces albo przekroczony próg); szczegóły są w dzienniku w wierszach `BŁĄD` i `UWAGA`.

```
sudo koha-shell katalog -c "perl $PWD/koha/aktualizuj.pl --proba" 2>&1 | tee aktualizuj-proba.log
sudo koha-shell katalog -c "perl $PWD/koha/aktualizuj.pl" 2>&1 | tee -a aktualizuj.log
```

Skrypt sprawdzono lokalnie na zaślepkach Koha z bazą SQLite (rekordy zapisywane jako MARCXML jak w Koha) i rekordach z prawdziwego zrzutu, na czterech kolejnych „dniach”: brak zmian po pierwszym załadowaniu, nowe rekordy z 978, zmienione rekordy, 977 z prawdziwego API BN (oba stany i stan nieznany), powrót rekordu do pliku (977 usunięte, 978 zachowane), dopisanie instytucji do `PK_INST`, ponowne uruchomienie bez zmian, próg znikniętych, błędy zapisu i indeksu.

## Codzienny przebieg z crona

Codziennie o 19:19 cron (jako root) uruchamia `cron/codziennie.sh`, który:

1. uruchamia `pk-book-daily-acq.pl` jako właściciel katalogu projektu (pobranie zrzutu, kroki 1–3),
2. gdy to się udało, uruchamia `koha/aktualizuj.pl --data <dziś> --procesy 8` przez `koha-shell katalog` (kroki 4–5),
3. zapisuje pełny dziennik w `dzienniki/RRRR-MM-DD.log` (dzienniki starsze niż 90 dni są usuwane),
4. wysyła e-mailem na adres z `MAILTO` podsumowanie: temat `pk-book-daily-acq RRRR-MM-DD: OK` albo `BLAD`, w treści dziennik bez wierszy postępu i z liczbą rekordów oznaczonych 977 według stanu.

Dwa przebiegi naraz się nie uruchomią (blokada `dzienniki/.lock`). Rekord `b0000002532133` (wskaźnik „`” w polu 388) daje codziennie `BŁĄD`, więc dopóki BN go nie poprawi, temat wiadomości to `BLAD`; inne błędy widać w treści.

Instalacja (wpis w `/etc/cron.d` musi mieć nazwę bez kropki):

```
sudo install -m 644 cron/pk-book-daily-acq /etc/cron.d/pk-book-daily-acq
sudo nano /etc/cron.d/pk-book-daily-acq     # adres w MAILTO; ścieżka, gdy projekt jest gdzie indziej
```

Poczta idzie przez `/usr/sbin/sendmail` (tu: msmtp). Ręczne uruchomienie całości tak jak z crona: `sudo MAILTO=adres cron/codziennie.sh`.

Zmienne dla `cron/codziennie.sh` (można je ustawić w pliku crona): `PK_INSTANCJA` (domyślnie `katalog`), `PK_PROCESY` (8), `PK_TRZYMAJ_DZIENNIKI` (90).
