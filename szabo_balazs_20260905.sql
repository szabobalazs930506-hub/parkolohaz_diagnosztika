-- ============================================================================
-- File: szabo_balazs_20260905.sql
-- Author: Szabó Balázs
-- Copyright: 2026, Szabó Balázs
-- Group: 2026/27 SZOFT II/E
-- Date: 2026-12-20
-- Github: https://github.com
-- ============================================================================

-- ============================================================================
-- I. DIAGNOSZTIKA ÉS HIBAELEMZÉS (parkolohaz1.sql és parkolohaz2.sql)
-- ============================================================================
-- 1. elszamolas trigger (parkolohaz1.sql, parkolohaz2.sql):
--    - Hiba: Nem vizsgálja, hogy a parkolás ténylegesen most zárult-e le
--      (OLD.vege IS NULL AND NEW.vege IS NOT NULL). Más oszlop módosításakor
--      vagy duplikált UPDATE esetén többször is hozzáadja az összeget.
--    - Javítás: Feltétel hozzáadása (IF OLD.vege IS NULL AND NEW.vege IS NOT NULL
--      AND NEW.vege >= OLD.kezdete THEN ...).
--
-- 2. szimulacio EVENT (parkolohaz2.sql):
--    - Hiba: Az új autó beszúrásakor az "INSERT INTO parkolasok VALUES(v_rendszam,NOW());"
--      utasításból hiányzik az oszloplista, miközben a táblának 4 oszlopa van
--      (sorszam, kezdete, vege, rendszam). Ez SQL #1136 hibát okoz.
--    - Javítás: "INSERT INTO parkolasok(rendszam, kezdete) VALUES(v_rendszam, NOW());"
--
-- 3. beszuras trigger (parkolohaz1.sql, parkolohaz2.sql):
--    - Hiba: A "WHERE megnevezes=melyik AND eloszlas>=db" feltétel a ">=" miatt
--      1-gyel túllépi a keretet (pl. Régi: eloszlas=5, de db=6 lett).
--    - Javítás: Szigorú reláció használata ("eloszlas > db").
--
-- 4. Idegen kulcs (#1451 hiba) és adatbiztonsági naplózás:
--    - A parkolasok_ibfk_1 alapértelmezett RESTRICT szabálya megakadályozza az
--      autók törlését. Megoldás: ON DELETE CASCADE (vagy SET NULL) + audit napló.
-- ============================================================================

USE `parkolohaz`;

-- ----------------------------------------------------------------------------
-- 1. JAVÍTÁS: elszamolas trigger (biztonságos kalkuláció)
-- ----------------------------------------------------------------------------
DROP TRIGGER IF EXISTS `elszamolas`;
DELIMITER $$
CREATE TRIGGER `elszamolas` AFTER UPDATE ON `parkolasok` FOR EACH ROW
BEGIN
    DECLARE kulonbseg INT;
    IF OLD.vege IS NULL AND NEW.vege IS NOT NULL AND NEW.vege >= OLD.kezdete THEN
        SET kulonbseg = TIMESTAMPDIFF(MINUTE, OLD.kezdete, NEW.vege);
        UPDATE autok 
        SET osszeg = osszeg + (kulonbseg * 100) 
        WHERE rendszam = OLD.rendszam;
    END IF;
END$$
DELIMITER ;

-- ----------------------------------------------------------------------------
-- 2. JAVÍTÁS: beszuras trigger (helyes darabszám-korlát)
-- ----------------------------------------------------------------------------
DROP TRIGGER IF EXISTS `beszuras`;
DELIMITER $$
CREATE TRIGGER `beszuras` AFTER INSERT ON `rendszamok` FOR EACH ROW
BEGIN
    DECLARE melyik VARCHAR(10) DEFAULT "";
    IF SUBSTR(NEW.rendszam, 4, 1) >= "A" THEN
        SET melyik = "Új";
    ELSEIF SUBSTR(NEW.rendszam, 3, 1) >= "A" THEN
        SET melyik = "Közepes";
    ELSE
        SET melyik = "Régi";
    END IF;
    UPDATE statisztika SET db = db + 1 WHERE megnevezes = melyik AND arany > db;
END$$
DELIMITER ;

-- ----------------------------------------------------------------------------
-- 3. JAVÍTÁS: szimulacio EVENT (parkolohaz2.sql INSERT hiba javítása)
-- ----------------------------------------------------------------------------
DROP EVENT IF EXISTS `szimulacio`;
DELIMITER $$
CREATE EVENT `szimulacio` ON SCHEDULE EVERY 5 SECOND STARTS CURRENT_TIMESTAMP ON COMPLETION NOT PRESERVE ENABLE DO
BEGIN
    DECLARE v_rendszam VARCHAR(7);
    DECLARE kovetkezo_mp INT;
    DECLARE kovetkezo_ido DATETIME;

    SELECT kovetkezo INTO kovetkezo_ido FROM szimulacio_idozites LIMIT 1;
    IF NOW() >= kovetkezo_ido THEN
        SET v_rendszam = (SELECT rendszam FROM rendszamok ORDER BY RAND() LIMIT 1);

        IF (SELECT COUNT(*) FROM autok WHERE rendszam = v_rendszam) = 1 THEN
            IF (SELECT COUNT(*) FROM parkolasok WHERE vege IS NULL AND rendszam = v_rendszam) = 1 THEN
                UPDATE parkolasok SET vege = NOW() WHERE vege IS NULL AND rendszam = v_rendszam;
            ELSE
                INSERT INTO parkolasok(rendszam, kezdete) VALUES (v_rendszam, NOW());
            END IF;
        ELSE
            INSERT INTO autok(rendszam, osszeg) VALUES(v_rendszam, 0);
            INSERT INTO parkolasok(rendszam, kezdete) VALUES(v_rendszam, NOW());
        END IF;

        SET kovetkezo_mp = FLOOR(10 + RAND() * 290);
        UPDATE szimulacio_idozites SET kovetkezo = NOW() + INTERVAL kovetkezo_mp SECOND;
    END IF;
END$$
DELIMITER ;

-- ----------------------------------------------------------------------------
-- 4. ADATBIZTONSÁGI NAPLÓZÁS (KI, MIKOR, MIT MÓDOSÍTOTT / TÖRÖLT) + FK JAVÍTÁS
-- ----------------------------------------------------------------------------
DROP TABLE IF EXISTS `audit_naplo`;
CREATE TABLE `audit_naplo` (
    `id` INT AUTO_INCREMENT PRIMARY KEY,
    `muvelet` VARCHAR(20) NOT NULL,
    `mikor` DATETIME DEFAULT CURRENT_TIMESTAMP,
    `ki` VARCHAR(100) NOT NULL,
    `tabla` VARCHAR(50) NOT NULL,
    `regi_ertek` VARCHAR(255),
    `uj_ertek` VARCHAR(255)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

-- Autók tábla módosításának naplózása (OLD és NEW összeg)
DROP TRIGGER IF EXISTS `autok_update_naplo`;
DELIMITER $$
CREATE TRIGGER `autok_update_naplo` AFTER UPDATE ON `autok` FOR EACH ROW
BEGIN
    IF OLD.osszeg <> NEW.osszeg THEN
        INSERT INTO audit_naplo (muvelet, mikor, ki, tabla, regi_ertek, uj_ertek)
        VALUES ('MÓDOSÍTÁS', NOW(), CURRENT_USER(), 'autok',
                CONCAT(OLD.rendszam, ': ', OLD.osszeg),
                CONCAT(NEW.rendszam, ': ', NEW.osszeg));
    END IF;
END$$
DELIMITER ;

-- Autók törlésének naplózása
DROP TRIGGER IF EXISTS `autok_delete_naplo`;
DELIMITER $$
CREATE TRIGGER `autok_delete_naplo` AFTER DELETE ON `autok` FOR EACH ROW
BEGIN
    INSERT INTO audit_naplo (muvelet, mikor, ki, tabla, regi_ertek, uj_ertek)
    VALUES ('TÖRLÉS', NOW(), CURRENT_USER(), 'autok', OLD.rendszam, NULL);
END$$
DELIMITER ;

-- Parkolások törlésének naplózása
DROP TRIGGER IF EXISTS `parkolasok_delete_naplo`;
DELIMITER $$
CREATE TRIGGER `parkolasok_delete_naplo` AFTER DELETE ON `parkolasok` FOR EACH ROW
BEGIN
    INSERT INTO audit_naplo (muvelet, mikor, ki, tabla, regi_ertek, uj_ertek)
    VALUES ('TÖRLÉS', NOW(), CURRENT_USER(), 'parkolasok',
            CONCAT('sorszam=', OLD.sorszam, ', rendszam=', OLD.rendszam), NULL);
END$$
DELIMITER ;

-- Idegen kulcs frissítése ON DELETE CASCADE-re, hogy a törlés #1451 hiba nélkül fusson
ALTER TABLE `parkolasok` DROP FOREIGN KEY `parkolasok_ibfk_1`;
ALTER TABLE `parkolasok`
    ADD CONSTRAINT `parkolasok_ibfk_1`
    FOREIGN KEY (`rendszam`) REFERENCES `autok` (`rendszam`)
    ON DELETE CASCADE ON UPDATE CASCADE;