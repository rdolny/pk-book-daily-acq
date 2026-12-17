-- Usuwa wszystkie rekordy bibliograficzne i egzemplarze z instancji Koha
-- przed pierwszym załadowaniem. TYLKO dla instancji bez danych do
-- zachowania (np. testowej): usuwa też kaskadowo rezerwacje, wpisy na
-- półkach, tagi, oceny itp. powiązane z rekordami.
--
-- Najpierw kopia:  sudo koha-dump katalog
-- Uruchomienie:    sudo koha-mysql katalog < koha/wyczysc-rekordy.sql
--
-- Jeśli któraś tabela blokuje usunięcie (klucz obcy bez kaskady), MariaDB
-- zgłosi błąd, a transakcja zostanie wycofana w całości.

SELECT 'przed' AS etap,
       (SELECT COUNT(*) FROM biblio)         AS biblio,
       (SELECT COUNT(*) FROM items)          AS items,
       (SELECT COUNT(*) FROM deletedbiblio)  AS deletedbiblio,
       (SELECT COUNT(*) FROM deleteditems)   AS deleteditems;

START TRANSACTION;
DELETE FROM biblio;
DELETE FROM deletedbiblio_metadata;
DELETE FROM deletedbiblioitems;
DELETE FROM deletedbiblio;
DELETE FROM deleteditems;
COMMIT;

-- Numeracja od 1 (działa, bo tabele są puste)
ALTER TABLE biblio          AUTO_INCREMENT = 1;
ALTER TABLE biblioitems     AUTO_INCREMENT = 1;
ALTER TABLE biblio_metadata AUTO_INCREMENT = 1;
ALTER TABLE items           AUTO_INCREMENT = 1;

-- Stan ładowania z poprzednich prób
DROP TABLE IF EXISTS pk_stan;

SELECT 'po' AS etap,
       (SELECT COUNT(*) FROM biblio)         AS biblio,
       (SELECT COUNT(*) FROM items)          AS items,
       (SELECT COUNT(*) FROM deletedbiblio)  AS deletedbiblio,
       (SELECT COUNT(*) FROM deleteditems)   AS deleteditems;
