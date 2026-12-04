# DriverEvaluator

## Cél

A `DriverEvaluator.ps1` a HP-DCF kiértékelési komponense. Az aktuálisan alkalmazható HP AutoInstallable ajánlásokból ellenőrzött, időponthoz kötött snapshotot készít. Az ajánlásokhoz tartozó SoftPaq-binárisokat nem tölti le és nem telepíti. A HPIA életciklus-kezelése azonban a kiértékelés előtt szükség esetén letöltheti és kibonthatja a HPIA SoftPaqot.

```text
C:\HPIA\Automation\DriverEvaluator.ps1
```

## HPIA elemzési hatókör

```text
/Operation:Analyze
/Category:Drivers,Software,Firmware,Accessories
/Selection:All
/InstallType:AutoInstallable
/Action:List
/Noninteractive
/Debug
```

## Gyors, művelet nélküli útvonal

Normal módban először gyors helyi jogosultsági ellenőrzéseket végez. Letiltott framework, nem jogosult ütemezés vagy már létező aktuális `.success` jelzőfájl esetén minimális erőforrás-ráfordítással kilép; ilyenkor szándékosan nincs fölösleges HPIA-, hálózati-, riport- vagy log I/O.

## Normal végrehajtás

1. Konfiguráció beolvasása.
2. Framework `Enabled=1` ellenőrzése.
3. Az aktuális ütemezési előfordulás meghatározása.
4. A már sikeresen teljesített előfordulás kihagyása.
5. Evaluator mutex megszerzése.
6. Az aktuális HPIA release ellenőrzése; szükség esetén a HPIA telepítése vagy frissítése.
7. A kiértékeléshez ténylegesen használt HPIA fájlverzió rögzítése.
8. HPIA Analyze/List.
9. A friss HPIA JSON és ajánlási adatok ellenőrzése.
10. `ExcludeSoftPaqs` alkalmazása.
11. Az SPList és a manifest rögzítése.
12. `.success`, hiba esetén `.failed` jelzőfájl létrehozása.
13. Snapshotok megőrzésének kezelése.

A HPIA aktualitás-ellenőrzése csak akkor történik meg, amikor az Evaluator a tényleges kiértékelési útvonalig jut. Ha a szükséges HP CMSL parancsok nem érhetők el, a HP update információ nem kérdezhető le, vagy a szükséges HPIA telepítés/frissítés sikertelen, a kiértékelés hibával leáll; nem folytatódik egy potenciálisan elavult HPIA-val.

A HPIALifecycle a HPIA indítása előtt rögzíti a meglévő JSON-riportok állapotát, majd kiválasztja a futás során létrejött vagy módosult, érvényes riportok közül a legfrissebbet. A kiválasztott HPIA-eredmény és az ajánlási adatok ellenőrzése továbbra is az Evaluator feladata. A közös riportkiválasztást a `tests/HPDCFHPIAReport.Tests.ps1` teszteli.

Minden HPIA-folyamatra 90 perces korlát vonatkozik. Timeout esetén a DriverEvaluator leállítja a HPIA teljes folyamatfáját, és addig tartja a közös HPIA-mutexet, amíg az összes nyomon követett leszármazott folyamat le nem áll.

A Pester-tesztkészlet regressziós tesztje egy alfolyamatot indító PowerShell-szülőfolyamatot hoz létre, majd ellenőrzi, hogy timeout esetén mindkét folyamat leáll.

A 0 ajánlással végződő sikeres kiértékelés is érvényes snapshot.

## Ütemezés

A havi ütemezés több hétköznapi előfordulást is támogat a WeeksOfMonth beállítással, például 1,3; a -1 a hónap utolsó ilyen napját jelenti. A RunOnOrAfter bekapcsolja a felzárkózást: ha egy későbbi konfigurált előfordulás már elérkezett, az váltja fel a korábban elmulasztottat.

Az ütemezés kiszámítását a HPDCFScheduling.psm1 végzi. Bemenete a feloldott konfiguráció és egy explicit dátum; eredményként visszaadja a futási jogosultságot, az időszakazonosítót, a cél dátumot, az ütemezési módot és az indoklást. A registry olvasása és a végrehajtási döntések a DriverEvaluatorben maradnak. A függvény automatizált Pester tesztjei a tests/HPDCFScheduling.Tests.ps1 fájlban vannak, és PR-ellenőrzésként futnak.

A heti period ID az ISO hét sorszámát és évét használja, így az évhatár körüli első hét nem kaphat egy korábbi, azonos naptári évhez tartozó időszakkal azonos azonosítót. A számítás nem a .NET `ISOWeek` osztályra épül, ezért Windows PowerShell 5.1/.NET Framework alatt is működik. A Pester-tesztkészlet CI-ben PowerShell 7 és Windows PowerShell 5.1 alatt is lefut.

## `-ForceRun`

```powershell
DriverEvaluator.ps1 -ForceRun
```

Megkerüli a framework engedélyezését, az ütemezési jogosultságot és az aktuális előfordulás `.success` jelzőfájlját. A kizárási lista továbbra is érvényes. Ha az aktuális időszak snapshotjára függő deployment átadás hivatkozik, a ForceRun naplózza az okot és kihagyja a kiértékelést, hogy ne cserélje le a telepítés rögzített bemenetét.

## Snapshot struktúra

```text
C:\HPIA\IAReport\Snapshots\Evaluation-2026-08-W3.manifest.json
C:\HPIA\IAReport\Snapshots\Evaluation-2026-08-W3.splist.txt
C:\HPIA\IAReport\Snapshots\Evaluation-2026-08-W3.success
```

Hibajelző fájl: `Evaluation-2026-08-W3.failed`.

A snapshot sikeres telepítése után a DriverDeployment létrehozza a tartós `.deployed` completion markert. A `.deployed` nem feltétele az evaluation snapshot teljességének; azt rögzíti, hogy a snapshot később sikeres vagy újraindítást igénylő telepítési végállapotot ért el.

A manifest a kiértékeléshez ténylegesen használt teljes HPIA fájlverziót is rögzíti a `HPIAVersion` mezőben.

A teljes sikeres snapshot az egymáshoz tartozó manifest + SPList + `.success` hármas. Az SPList rögzíti a kiértékeléskor jóváhagyott SoftPaq ID-ket; a Deployer később nem cseréli ezeket újabb ajánlásokra. A `W1`, `W3` és `WL` rendre az első, harmadik és utolsó előfordulást jelöli. Alapértelmezetten a legutóbbi 6 snapshot-csoport marad meg, a hozzájuk tartozó `.deployed` markerrel együtt. A sorrendet a manifestben és a success/failed markerekben rögzített időbélyeg határozza meg; ezek hiányában a fájl módosítási ideje a tartalék. A csak `.failed` markerrel rendelkező időszakok is bekerülnek a retentionbe, és a lejáratukkor törlődnek. A függő deployment átadás által hivatkozott snapshot a normál retention darabszámán felül is megmarad.

`MonthMode=Specific` esetén a `SpecificMonths` listának legalább egy 1 és 12 közötti hónapot kell tartalmaznia. Az üres lista érvénytelen konfiguráció: az Evaluator hibaként naplózza, és nem marad észrevétlenül örökké futásra alkalmatlan.

## Log

```text
C:\HPIA\IAReport\DriverEvaluator-<ComputerName>.log
```

A log a HPIA aktualitás-ellenőrzésének eredményét és a kiértékeléshez ténylegesen használt teljes HPIA fájlverziót is rögzíti. A teljes kiértékelés végén géppel feldolgozható `SUMMARY|...` sor készül. A nagyon korai, művelet nélküli kilépések szándékosan nem generálnak fölösleges log I/O-t.

A közös HPDCFLogging modul két üres sorral választja el az egymást követő futásblokkokat. A DriverEvaluator és a DriverDeployer továbbra is külön komponensenkénti naplófájlba ír.

## Kapcsolat a DriverDeployerrel

Az Evaluator nem indítja közvetlenül a Deployert. A Scheduled Task két szekvenciális művelete vezérli a folyamatot: előbb a DriverEvaluator, utána a DriverDeployer fut.
