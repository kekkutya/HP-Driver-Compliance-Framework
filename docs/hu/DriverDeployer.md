# DriverDeployer

## Cél

A `DriverDeployer.ps1` a HP-DCF rollout jogosultságát kezelő, elhalasztott telepítést folytató és telepítési átadást végző komponense.

```text
C:\HPIA\Automation\DriverDeployer.ps1
```

Normal/`-ForceRun` esetén a dedikált DriverDeployment PSADT-t indítja. Ezeken az útvonalakon nincs deployment előtti HPIA-frissítés; a rögzített evaluation eredmény kerül telepítésre. `-ForceAll` esetén PSADT nélkül, előzetes HPIA aktualitás-ellenőrzés után közvetlenül HPIA-t futtat.

## Normal végrehajtás

1. Framework/Deployer konfiguráció beolvasása.
2. Framework és DriverDeployer `Enabled=1` megkövetelése.
3. A megőrzött PSADT elhalasztási állapot vizsgálata; ha az átadáshoz tartozó snapshot már telepített, az elavult állapot törlődik, egyébként az elhalasztott telepítés folytatása elsőbbséget élvez az új snapshot kiválasztásával szemben.
4. Feloldatlan `Deployment.active` mellett nincs új átadás.
5. Legfrissebb teljes Evaluation snapshot kiválasztása; egyező `.deployed` completion marker esetén `AlreadyDeployed` eredménnyel nincs új telepítés.
6. 0 ajánlás esetén `NoRecommendations`.
7. Pilot/Broad jogosultság.
8. Aktuális `ExcludeSoftPaqs` újraalkalmazása.
9. Másik aktív PSADT ellenőrzése.
10. A HP-kapcsolat előzetes ellenőrzése.
11. A telepítési átadás és foglalás létrehozása.
12. DriverDeployment PSADT indítása.

A DriverDeployer és a DriverEvaluator ugyanazt a nem várakozó, globális HPIA-mutexet használja. Ha a HPIA foglalt, a Deployer `HPIAExecutionBusy` eredménnyel későbbi ütemezett futásra hagyja a műveletet. A DriverDeployment külön PSADT-folyamatként indul, ezért a Scheduled Task négyórás futásidő-korlátja nem korlátozza ezt a folyamatot. A DriverDeployment saját, 90 perces HPIA-időkorlátot alkalmaz. Ha nem igazolható a HPIA-folyamatfa leállása, a párhuzamos HP-DCF HPIA-használat elkerülése érdekében megtartja a mutexet és ritkított ellenőrzéssel vár; ilyenkor kézi beavatkozásra vagy újraindításra lehet szükség.

A ForceAll a HPIALifecycle közös függvényével választja ki az előzetes vizsgálat során létrejött vagy módosult, érvényes JSON-riportok közül a legfrissebbet. A ForceAll-specifikus exit code, műveleti státusz, általános OS-referencia és SSM-megfelelőség ellenőrzése a DriverDeployerben marad.

## Ringek

```text
Ring           = Broad
BroadDelayDays = 21
```

A Pilot azonnal telepítésre jogosult, és a `BroadDelayDays` értékét figyelmen kívül hagyja. A Broad telepítési jogosultsága = snapshot időbélyege + `BroadDelayDays`.

## `-ForceRun`

```powershell
DriverDeployer.ps1 -ForceRun
```

Érvényes, teljes Evaluation snapshotot igényel, de megkerüli a Framework/DriverDeployer engedélyezést és a ring szerinti késleltetést. Az aktuális kizárási lista, az aktív PSADT-folyamat ellenőrzése és az elhalasztott/aktív telepítés védelme továbbra is érvényes. Snapshot nélkül a ForceRun nem tud telepítést indítani.

## `-ForceAll`

```powershell
DriverDeployer.ps1 -ForceAll
```

Ez a közvetlen helyreállítási útvonal:

- nem használ Evaluation snapshotot vagy SPListet;
- megkerüli az engedélyezést, ringet, kizárásokat és PSADT-t;
- az Evaluatorral közös globális mutexet használ, és minden HPIA-folyamatra 90 perces időkorlátot alkalmaz; timeout esetén az ownership feloldása előtt ellenőrzi a nyomon követett leszármazott folyamatok leállását;
- szükség esetén ellenőrzi és frissíti a HPIA-t, majd a tényleges teljes HPIA fájlverziót naplózza;
- remediation előtt fail-closed Analyze/List előellenőrzést végez; HPIA-frissítési vagy előellenőrzési hiba esetén nem telepít;
- csak Drivers/Software/Firmware/Accessories kategóriát, `AutoInstallable` és `Action:Install` beállítást használ;
- a `0`, `256`, `1641`, `3010` kódot sikernek, a `3020`, `4098`, `4099` és ismeretlen kódot hibának tekinti;
- siker után törli a régi HP-DCF snapshot-, átadási és kapcsolódó DriverDeployment defer állapotot.

## Elhalasztott telepítés folytatása

A Deployer a telepített DriverDeployment PSADT metaadatai alapján meghatározza az InstallName értékét, és ellenőrzi:

```text
HKLM\SOFTWARE\PSAppDeployToolkit\DeferHistory\<InstallName>
```

Meglévő elhalasztási állapot esetén a Deployer először ellenőrzi, hogy a megőrzött átadás olyan snapshotra mutat-e, amelyhez már tartozik egyező `.deployed` completion marker. Az ilyen állapot elavult, ezért `AlreadyDeployed` eredménnyel eltávolításra kerül. Egyébként az elhalasztott telepítés folytatása elsőbbséget élvez az új snapshot kiválasztásával szemben. Másik aktív PSADT mellett a folytatást egy későbbi futásra halasztja. Újraindítás előtt az eredeti teljes snapshotot az execution ID alapján újra megnyitja, ellenőrzi a manifestet, az SPListet és a sikerjelzőt, majd az aktuális `ExcludeSoftPaqs` listával újraszűri. Az átadási SPList az új szűrt listára cserélődik, és a kérés megőrzi a futás módját. Ha minden SoftPaq kizárt, törli a defer- és átadási állapotot, de nem ír `.deployed` markert. Hiányzó vagy érvénytelen snapshot esetén először megőrzi az állapotot kivizsgálásra; ha az eredeti kérés létrehozásától számítva legalább 24 órán át nem oldható fel a forrás és PSADT sem fut, törli a defer- és átadási állapotot, majd `DeferredSnapshotExpired` indokkal kilép. A kérés eredeti létrehozási időpontja a folytatási próbálkozások között megmarad. Hiányzó vagy érvénytelen snapshot esetén nem indítja újra a PSADT-t.

## Telepítési átadás

```text
C:\HPIA\IAReport\Deployment\Deployment.request.json
C:\HPIA\IAReport\Deployment\Deployment.splist.txt
C:\HPIA\IAReport\Deployment\Deployment.active
C:\HPIA\IAReport\Deployment\Deployment.retry.json
```

A telepítési SPList a rögzített snapshot SoftPaqjait tartalmazza az aktuális kizárás újbóli alkalmazása után. A `Deployment.active` jelzőfájl közvetlenül a PSADT indítása előtt jön létre, és `CreatedAt` időbélyeget tartalmaz; indítási hiba esetén a Deployer eltávolítja. Defer állapot nélküli, legalább 24 órás jelzőfájlt csak akkor állít helyre automatikusan, ha PSADT folyamat sem fut. Hibás vagy jövőbeli időbélyeg esetén fail-closed módon megőrzi az állapotot. Sikeres vagy újraindítást igénylő végállapot után a DriverDeployment először létrehozza a snapshothoz tartozó tartós `.deployed` completion markert, majd eltávolítja a tranzakciós átadási fájlokat. Elhalasztás esetén az átadási és PSADT defer állapot megmarad a későbbi folytatáshoz.

A `Deployment.retry.json` snapshot-végrehajtási azonosító szerint tartja nyilván a HPIA-indításokat. A felhasználói halasztás nem fogyaszt próbát; a próbát közvetlenül a HPIA indítása előtt rögzíti, ezért a PSADT megszakadása is beleszámít. Egy snapshot automatikusan legfeljebb háromszor indítható el; a korlát elérése után a Deployer `DeploymentRetryLimitReached` indokkal leáll, és eltávolítja az esetleg megmaradt defer- és átadási állapotot, hogy később új snapshotot vehessen figyelembe. Új snapshot új számlálót kap. A kifejezett `ForceRun` felülbírálja az automatikus korlátot, miközben az aktuális kizárások továbbra is érvényesek. Érvénytelen próbanyilvántartásnál az automatikus telepítés fail-closed módon leáll, és `RetryStateInvalid` jelenik meg.

HPIA-időtúllépéskor a napló tartalmazza a snapshot azonosítóját, a próbák számát, a telepítési SoftPaq-listát és – ha elérhető – a friss HPIA debug napló utolsó sorait. A debug napló nem minden esetben nevezi meg azt a SoftPaqot, amely a timeout pillanatában éppen futott.

## Kapcsolat előzetes ellenőrzése

Új Normal/ForceRun átadás előtt egy rövid HEAD kérés ellenőrzi a HP HPIA végpont elérhetőségét. Sikertelen előzetes ellenőrzés esetén nincs átadás; egy későbbi futás újrapróbálhatja.

## Log

```text
C:\HPIA\IAReport\DriverDeployer-<ComputerName>.log
```

A közös HPDCFLogging modul minden futásblokk előtt két üres sort ír, így az egymást követő futások könnyen elkülöníthetők. A DriverEvaluator és a DriverDeployer külön komponensenkénti naplófájlt használ. A `SUMMARY|...` rekord tartalmazza a futásmódot, a kimenetelt, az indokot, a snapshot végrehajtási azonosítóját, a ténylegesen átadott SoftPaqok számát és a futás időtartamát.

A végső `SUMMARY|...` tartalmazza a módot, az eredményt, az okot, a snapshot végrehajtási azonosítóját, a ténylegesen telepítendő SoftPaqok számát és a futási időt.
