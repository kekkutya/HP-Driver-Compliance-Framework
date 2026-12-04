# Hibaelhárítás

## Runtime

```powershell
Test-Path "C:\HPIA\Automation\DriverEvaluator.ps1"
Test-Path "C:\HPIA\Automation\DriverDeployer.ps1"
Test-Path "C:\HPIA\HP Image Assistant\HPImageAssistant.exe"
Test-Path "C:\HPIA\DriverDeployment\Invoke-AppDeployToolkit.exe"
```

## Scheduled Task

```powershell
Get-ScheduledTask -TaskName "HP Driver Compliance Framework"
Get-ScheduledTaskInfo -TaskName "HP Driver Compliance Framework"
```

A várt task `SYSTEM` fiókban, `Highest` jogosultsággal fut, és két egymás utáni `powershell.exe` műveletet tartalmaz: előbb az Evaluatort, majd a Deployert. A példánykezelés `IgnoreNew`, a futásidő-korlát négy óra. Ellenőrzés:

```powershell
(Get-ScheduledTask -TaskName "HP Driver Compliance Framework").Actions |
    Select-Object Execute, Argument
(Get-ScheduledTask -TaskName "HP Driver Compliance Framework").Settings |
    Select-Object MultipleInstances, ExecutionTimeLimit
```

## Nincs új Evaluator-napló

Ez lehet teljesen normális. Letiltott framework, nem jogosult ütemezés vagy már meglévő aktuális `.success` jelzőfájl esetén az Evaluator szándékosan a naplózási és egyéb I/O-műveletek előtt, minimális erőforrás-ráfordítással kilép.

Teljes diagnosztikai kiértékelés:

```powershell
C:\HPIA\Automation\DriverEvaluator.ps1 -ForceRun
```

## Snapshot

```powershell
Get-ChildItem "C:\HPIA\IAReport\Snapshots"
```

Teljes sikeres snapshot: egymáshoz tartozó `.manifest.json`, `.splist.txt` és `.success` fájl. Sikertelen próbálkozáskor `.failed` marker jelöli az adott időszakot; a retention ezeket a csak-hiba csoportokat is figyelembe veszi. A 0 ajánlást tartalmazó snapshot is érvényes; ilyenkor a Deployer `NoRecommendations` eredménnyel, PSADT indítása nélkül kilép. Az egyező `Evaluation-<period>.deployed` marker azt rögzíti, hogy a snapshot már sikeres vagy újraindítást igénylő telepítési végállapotot ért el; a későbbi Normal futások `AlreadyDeployed` eredménnyel, PSADT indítása nélkül lépnek ki.

## A Deployer NoAction eredményének okai

Napló:

```text
C:\HPIA\IAReport\DriverDeployer-<ComputerName>.log
```

Gyakori okok: `FrameworkDisabled`, `DriverDeployerDisabled`, `NoValidSnapshot`, `NoRecommendations`, `AlreadyDeployed`, `RingNotEligible`, `NoApplicableSoftPaqs`, `PSADTBusy`, `NoInternetConnection`, `HPIAExecutionBusy`, `DeploymentActive`, `DeploymentRetryLimitReached`, `RetryStateInvalid`, `DeferredResume`.

## Elhalasztott telepítés

```text
HKLM\SOFTWARE\PSAppDeployToolkit\DeferHistory
```

A DriverDeploymenthez tartozó elhalasztási állapot esetén a Deployer először ellenőrzi a megőrzött átadáshoz tartozó snapshotot. Ha ehhez már egyező `.deployed` marker tartozik, az elavult defer- és átadási állapot `AlreadyDeployed` eredménnyel törlődik. Egyébként a folytatás megelőzi az új snapshot feldolgozását. Indítás előtt az eredeti rögzített snapshotot az execution ID alapján újra megnyitja, majd az aktuális `ExcludeSoftPaqs` listával ismét szűri. Ha minden SoftPaq kizárt, törli a defer- és átadási állapotot `.deployed` marker írása nélkül. Másik aktív PSADT mellett későbbre halasztja.

## Telepítési átadás

```text
C:\HPIA\IAReport\Deployment\Deployment.request.json
C:\HPIA\IAReport\Deployment\Deployment.splist.txt
C:\HPIA\IAReport\Deployment\Deployment.active
C:\HPIA\IAReport\Deployment\Deployment.retry.json
```

A defer állapot nélküli aktív jelzőt csak akkor állítja helyre automatikusan, ha érvényes `CreatedAt` időbélyege legalább 24 órás, és PSADT folyamat sem fut. Ekkor a régi átadási fájlok is törlődnek. A defer állapot megakadályozza az aktív jelző helyreállítását. Ha egy függő snapshot továbbra sem található, az eredeti kérés legalább 24 órás, és PSADT sem fut, a Deployer törli a defer- és átadási állapotot, majd DeferredSnapshotExpired indokkal kilép. Hiányzó, hibás vagy jövőbeli időbélyeg esetén az állapotot kivizsgálásig megőrzi.

## Konfigurációs hibák és időkorlátok

Az érvénytelen DriverEvaluator registry-konfiguráció `ERROR` bejegyzésként bekerül az Evaluator logba a kilépés előtt. `MonthMode=Specific` esetén az üres `SpecificMonths` lista explicit konfigurációs hiba.

A DriverDeployer és a DriverEvaluator közös mutexszel szerializálja a HPIA-műveleteit. A DriverDeployment közvetlenül a HPIA indítása előtt ugyanezt a mutexet szerzi meg, legfeljebb 90 perces várakozással. Ha a mutex megszerzése túllépi a korlátot, törli a defer- és handoff-állapotot, hogy a snapshot újrapróbálható legyen. A DriverDeployment 90 perces időkorlátja a HPIA gyermekfolyamatait is magában foglalja. Minden HPIA-indítás növeli a snapshothoz tartozó tartós próbák számát a `C:\HPIA\IAReport\Deployment\Deployment.retry.json` fájlban; normál automatikus futás egy snapshotot legfeljebb háromszor indít. Az új snapshot új számlálót kap, a kifejezett `ForceRun` felülbírálja a korlátot. A `DeploymentRetryLimitReached` azt jelenti, hogy az aktuális snapshot elérte a próbakeretet; a `RetryStateInvalid` azt, hogy az automatikus telepítés nem tudta validálni a mentett próbanyilvántartást. Timeoutkor a napló tartalmazza a rögzített SoftPaq-listát és – ha elérhető – a HPIA debug napló friss sorait; ezek nem feltétlenül azonosítják pontosan a futó SoftPaqot. Az első öt folyamatleállítási kísérlet után a kísérleteket ritkítja. Ha nem igazolható a folyamatfa leállása, megtartja a mutexet, hogy ne induljon párhuzamos HP-DCF HPIA-művelet. A Scheduled Task négyórás korlátja nem felügyeli a külön indított PSADT-folyamatot. Ha a folyamatot nem lehet leállítani, kézi beavatkozásra vagy újraindításra lehet szükség.

## Ring

```powershell
Get-ItemProperty "HKLM:\SOFTWARE\HPDriverComplianceFramework\DriverDeployer" |
    Select-Object Enabled, Ring, BroadDelayDays
```

Ha a registryben nincs `BroadDelayDays`, a beépített alapérték 21 nap. A Pilot azonnal telepítésre jogosult; a Broad a sikeres snapshot időbélyege és a késleltetés után. A tényleges beállítás és a számított `Ring eligible at` időpont a Deployer naplójában látszik.

## SoftPaq kizárások

```powershell
Get-ItemProperty "HKLM:\SOFTWARE\HPDriverComplianceFramework" |
    Select-Object Enabled, ExcludeSoftPaqs
```

Az Evaluator a snapshot létrehozása előtt szűr. A Deployer Normal/ForceRun módban közvetlenül az átadás előtt ismét ellenőriz, és az elhalasztott folytatás előtt is az aktuális listát alkalmazza. A `-ForceAll` szándékosan megkerüli a kizárásokat.

## HPIA kilépési kódok

```text
0     sikeres
256   nincs alkalmazható ajánlás
1641  sikeres; az újraindítás elindult
3010  sikeres; újraindítás szükséges
3020  egy vagy több SoftPaq telepítése sikertelen
4098  nincs internetkapcsolat
4099  érvénytelen SoftPaq-szám
```

## Store/MSIX PowerShell megjegyzés

A rekurzív HKLM registry-törlés Microsoft Store/MSIX PowerShell 7.6.5 alatt `Requested registry access is not allowed` hibát adott, miközben Windows PowerShell 5.1 és MSI-s PowerShell 7.6.5 alatt ugyanaz a művelet működött. Hasonló registry-provider hiba esetén először ellenőrizd a tényleges `pwsh.exe` útvonalát.
