-- Pola 975-979 projektu pk-book-daily-acq w domyślnym frameworku MARC (kod '').
--
-- Uruchomienie:  sudo koha-mysql katalog < koha/framework.sql
-- Potem:         sudo systemctl restart memcached && sudo koha-plack --restart katalog
--
-- Skrypt można uruchamiać wielokrotnie: najpierw usuwa definicje 975-979
-- z domyślnego frameworku, potem zakłada je od nowa.
--
-- hidden = 4: niewidoczne w OPAC, widoczne w interfejsie bibliotekarza
-- i w edytorze. tab = 9: zakładka 9 edytora.

START TRANSACTION;

DELETE FROM marc_subfield_structure
 WHERE frameworkcode = '' AND tagfield IN ('975', '976', '977', '978', '979');
DELETE FROM marc_tag_structure
 WHERE frameworkcode = '' AND tagfield IN ('975', '976', '977', '978', '979');

INSERT INTO marc_tag_structure
    (frameworkcode, tagfield, liblibrarian, libopac, repeatable, mandatory, important)
VALUES
    ('', '975', 'Instytucja katalogująca (040$a)', 'Instytucja katalogująca (040$a)', 1, 0, 0),
    ('', '976', 'Instytucja PK z egzemplarzami', 'Instytucja PK z egzemplarzami', 1, 0, 0),
    ('', '977', 'Stan rekordu w PK',             'Stan rekordu w PK',             0, 0, 0),
    ('', '978', 'Dodanie rekordu do Koha',       'Dodanie rekordu do Koha',       0, 0, 0),
    ('', '979', 'Utworzenie rekordu w BN',       'Utworzenie rekordu w BN',       0, 0, 0);

INSERT INTO marc_subfield_structure
    (frameworkcode, tagfield, tagsubfield, liblibrarian, libopac,
     repeatable, mandatory, important, tab, authorised_value, hidden, display_order)
VALUES
    ('', '975', 'a', 'Kod z 040$a przed ukośnikiem',    'Kod z 040$a przed ukośnikiem',    0, 0, 0, 9, NULL,      4, 0),
    ('', '976', 'a', 'Kod instytucji',                  'Kod instytucji',                  0, 0, 0, 9, 'PK_INST', 4, 0),
    ('', '976', 'd', 'Instytucja i data nabycia (INST_RRRR_MM_DD)', 'Instytucja i data nabycia (INST_RRRR_MM_DD)', 0, 0, 0, 9, NULL, 4, 1),
    ('', '977', 'a', 'Stan',                            'Stan',                            0, 0, 0, 9, NULL,      4, 0),
    ('', '977', 'd', 'Data zmiany stanu (RRRR-MM-DD)',  'Data zmiany stanu (RRRR-MM-DD)',  0, 0, 0, 9, NULL,      4, 1),
    ('', '977', 's', 'Scalono z rekordem (001)',        'Scalono z rekordem (001)',        0, 0, 0, 9, NULL,      4, 2),
    ('', '978', 'a', 'Data dodania (RRRR-MM-DD)',       'Data dodania (RRRR-MM-DD)',       0, 0, 0, 9, NULL,      4, 0),
    ('', '979', 'a', 'Data z 008/00-05 (RRRR-MM-DD)',   'Data z 008/00-05 (RRRR-MM-DD)',   0, 0, 0, 9, NULL,      4, 0);

COMMIT;
