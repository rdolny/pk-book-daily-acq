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

W zrzucie z 16.12.2026 nie ma ani jednego rekordu z etykietą inną niż trzy cyfry ani z uszkodzonym katalogiem, długością czy separatorami. Kontrola i tak zostaje, bo takie rekordy pojawiają się w innych zrzutach BN (np. w `bibs-all.marc`, gdy pole przekracza 9999 bajtów).
