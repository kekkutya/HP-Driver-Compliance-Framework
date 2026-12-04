# Architektúra

A HP Driver Compliance Framework különválasztja a **kiértékelés**, a **telepítési jogosultság** és az **interaktív telepítés** fázisát. Így egy adott időpontban létrehozott HP-ajánlások készlete ringeken keresztül később úgy telepíthető, hogy közben ne sodródjon automatikusan újabb SoftPaq-verziókra.

## Fő komponensek

- **HP CMSL** — a framework telepítése és a HPIA életciklus-kezelése.
- **HPIA** — eszközelemzés és tényleges helyreállítás.
- **DriverEvaluator** — a közös HPIA-életciklus-modult használja, csak listázást végző kiértékelést futtat és snapshotot hoz létre.
- **DriverDeployer** — snapshot-kiválasztás, ring- és exclusion-ellenőrzés, az elhalasztott telepítés folytatása és átadás; a ForceAll a közös HPIA-életciklus-modult használja.
- **HPIALifecycle** — kezeli a HPIA telepítését és folyamat-időkorlátait, valamint közös JSON-riport állapotfelmérést és kiválasztást biztosít az Evaluator és a ForceAll számára.
- **HPDCFLogging** — közös időbélyeges naplóformázás és két üres soros futáselválasztás; a komponensek külön naplófájlba írnak.
- **HPDCFScheduling** — a DriverEvaluator ütemezését a megadott konfiguráció és dátum alapján, külső állapot nélkül számolja ki.
- **HPDCFConfiguration** — a keretrendszer konfigurációs értékeinek, például a SoftPaq kizárási listának közös feldolgozása és normalizálása, beleértve az opcionális `sp` előtag egységes kezelését; a registry olvasása és az alkalmazás időzítése komponensenként marad.
- **HPDCFStateManagement** — a deployment ownership és snapshot retention biztonságos döntési logikája; a fájl- és registry-műveleteket a hívó komponens végzi.
- **DriverDeployment PSADT** — a Normal/ForceRun mód interaktív és elhalasztható telepítési rétege.
- **Framework PSADT** — a HP-DCF telepítése, javítása és eltávolítása, valamint a Scheduled Task kezelése.

## Scheduled Task orchestration

```text
Name: HP Driver Compliance Framework
Principal: SYSTEM
Futtatási szint: Highest
Trigger: bármely felhasználó bejelentkezése + 3 perc
Multiple instances: IgnoreNew
Futásidő-korlát: 4 óra
Indítás, amikor elérhető: True
Akkumulátorról indítás: engedélyezett
Akkumulátorra váltáskor leállítás: nem
```

Az installer a két műveletet ebben a sorrendben regisztrálja; mindkettő `powershell.exe`-vel, `SYSTEM` fiókban fut:

```text
1. DriverEvaluator.ps1
2. DriverDeployer.ps1
```

## Normal adatfolyam

Az Evaluator és a Deployer egyetlen feladat két szekvenciális művelete. A Deployer csak az Evaluator által teljesen rögzített snapshotot használja, és a telepítési jogosultság ellenőrzése előtt nem indít PSADT-t.

```text
Logon + 3 perc
   -> DriverEvaluator
      -> jogosultság
      -> HPIA release ellenőrzés / szükség esetén frissítés
      -> HPIA Analyze/List
      -> kizárás
      -> rögzített SPList + manifest + .success
   -> DriverDeployer
      -> elhalasztott telepítés folytatása / snapshot-kiválasztás
      -> ring + kizárás + PSADT-busy + kapcsolat-ellenőrzés
      -> Deployment.* átadás
   -> DriverDeployment PSADT
      -> felhasználói párbeszéd / elhalasztás
      -> HPIA-telepítés a rögzített SPList alapján
      -> siker/újraindítás után snapshot-specifikus .deployed marker
```

## ForceAll

Ez a kézi helyreállítási útvonal nem használ Evaluation snapshotot, nem alkalmaz SoftPaq kizárást, és közvetlenül indítja a HPIA-t. Az Evaluatorral közös mutex biztosítja, hogy a két HP-DCF komponens ne használja egyszerre a HPIA-t. A ForceAll preflight és remediation HPIA-folyamata külön-külön legfeljebb 90 percig futhat.

```text
DriverDeployer -ForceAll
   -> nincs Evaluation snapshot vagy snapshot SPList
   -> nincs PSADT
   -> ExcludeSoftPaqs bypass
   -> HPIA release ellenőrzés / szükség esetén frissítés
   -> Analyze/List AutoInstallable preflight
      -> generic OS reference (4104): fail-closed, nincs remediation
      -> csak explicit SSMCompliant=True recommendation
   -> transient, rögzített ForceAll SPList
      -> nincs telepíthető recommendation: siker, nincs remediation
   -> HPIA telepítés a validált ForceAll SPList alapján
   -> siker után a korábbi snapshot-/átadási/elhalasztási állapot és az átmeneti ForceAll SPList törlése
```

## Futásidejű struktúra

```text
C:\HPIA\
├── Automation\
│   ├── DriverEvaluator.ps1
│   ├── DriverDeployer.ps1
│   ├── HPIALifecycle.psm1
│   ├── HPDCFLogging.psm1
│   ├── HPDCFScheduling.psm1
│   ├── HPDCFConfiguration.psm1
│   └── HPDCFStateManagement.psm1
├── DriverDeployment\
├── HP Image Assistant\
└── IAReport\
    ├── Snapshots\
    └── Deployment\
```

## Állapot tulajdonlása

Az Evaluation állapot tulajdonosa a DriverEvaluator az `IAReport\Snapshots` alatt. A snapshot-specifikus `.deployed` completion markert a DriverDeployment írja a sikeres vagy újraindítást igénylő telepítés után. A `Deployment` alatti átadási fájlok a DriverDeployer/DriverDeployment munkafolyamathoz tartoznak; a tartós interaktív elhalasztási állapotot a PSADT kezeli a `DeferHistory` registry-ágban. A `Deployment.retry.json` a handoff és defer takarítása után is megőrzi az utolsó snapshot HPIA-indításainak számát; új snapshot kiválasztásakor új számlálás indul. A HPDCFStateManagement csak döntési és retention tervet számol; az ebből következő fájl- és registry-műveleteket a komponensek végzik. A függő átadás snapshotját a retention megőrzi, és a hiányzó snapshothoz tartozó defer-állapotot csak az eredeti kérés létrehozása után legalább 24 órával, futó PSADT hiányában oldja fel.

A `Deployment.active` automatikus helyreállításához legalább 24 órás jelzőfájl, hiányzó defer állapot és nem futó PSADT szükséges. A folytatott defer átadási SPListje mindig az eredeti rögzített snapshotból és az aktuális kizárási listából épül újra.

## Alapelvek

- A Normal működés explicit engedélyezést igényel, alapértelmezetten tiltott (fail-closed).
- Az Evaluator nem tölt le és nem telepít ajánlási SoftPaqot; a HPIA életciklus-kezelése szükség esetén letöltheti és kibonthatja a HPIA SoftPaqot.
- Az Evaluator a tényleges kiértékelés előtt ellenőrzi/frissíti a HPIA-t; Normal/ForceRun deployment előtt nincs új HPIA-frissítés.
- Az Evaluator védekező módon validálja a HPIA AutoInstallable eredményét, és csak explicit `SSMCompliant=True` recommendation kerülhet a snapshotba. A nem SSM-compliant vagy nem egyértelmű recommendation kimarad a snapshotból, és diagnosztikai metadataként megmarad.
- Az Evaluator a HPIA `4104` exit kódját fail-closed generic OS reference állapotként kezeli. Támogatott platform/OS reference nélkül létrejött recommendation nem kerül deployment snapshotba; a sikertelen occurrence újrapróbálható marad, így egy későbbi kiértékelés sikeres lehet, amikor a HP már támogatott reference-t publikál.
- A rögzített SPList a telepítés változatlan bemenete.
- A `.deployed` marker csak akkor jön létre, ha a PSADT sikeres vagy újraindítást igénylő végállapotot jelentett; a matching marker idempotenssé teszi a Normal futást.
- Az egyező `.deployed` marker biztosítja, hogy a snapshotot a későbbi Normal futások ne telepítsék újra.
- A kizárás a kiértékeléskor és közvetlenül a telepítés előtt is érvényesül.
- A Pilot azonnali, a Broad késleltetett.
- Másik aktív PSADT mellett nincs új átadás.
- A DriverEvaluator és a DriverDeployer HPIA-műveletei közös, nem várakozó globális HPIA-mutexet használnak. A DriverDeployment közvetlenül a HPIA-hívás előtt megvárja ugyanezt a mutexet, legfeljebb 90 percig; sikertelen várakozásnál törli a defer- és handoff-állapotot, így a snapshot újrapróbálható. Az Evaluator, a ForceAll és a DriverDeployment HPIA-műveleteire 90 perces időkorlát érvényes. A DriverDeployment ezen belül a gyermekfolyamatok befejezését is megvárja. Timeout esetén a HP-DCF tartósan rögzíti a snapshothoz tartozó próbát, naplózza a rögzített SoftPaq-listát és – ha elérhető – a friss HPIA debug kimenetét, majd leállítja és ellenőrzi a nyomon követett folyamatfát, mielőtt elengedi a mutexet vagy törli a defer-állapotot. Egy snapshot automatikusan legfeljebb háromszor indítható el; a kifejezett ForceRun felülbírálja ezt a korlátot, az új snapshot pedig új számlálót kap. A folyamatfa leállítását az első öt próbálkozáskor másodpercenként, utána ötpercenként kísérli meg, miközben továbbra is ellenőrzi a folyamatfát. Ha a leállás nem igazolható, a mutexet megtartja; kézi beavatkozásra vagy újraindításra lehet szükség. A Scheduled Task négyórás korlátja csak a saját műveleteire vonatkozik, nem felügyeli a külön indított PSADT-folyamatot.
- A ForceAll explicit, közvetlen helyreállítási útvonal, amely a remediation előtt HPIA aktualitás-ellenőrzést és fail-closed Analyze/List preflightot végez. Az Evaluation snapshotot, a ring jogosultságot, a kizárásokat és a PSADT-t bypassolja, de csak támogatott platform/OS reference-ből származó, explicit `SSMCompliant=True` recommendation telepíthető a transient, rögzített ForceAll SPListből.
