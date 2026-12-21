import Foundation

/// The names a Romanian news desk writes every day: institutions with their spellings, places,
/// given names and roles. Small static tables; everything else is recognized by shape.
enum EntityGazetteer {
    /// Institution → the ways it is written (nominative; case endings are handled by stemming).
    static let institutions: [(display: String, forms: [String])] = [
        ("BNR", ["bnr", "banca nationala", "banca nationala a romaniei"]), ("ANAF", ["anaf", "agentia nationala de administrare fiscala"]),
        ("CCR", ["ccr", "curtea constitutionala", "curtea constitutionala a romaniei"]), ("NATO", ["nato", "alianta nord atlantica"]),
        ("MAE", ["mae", "ministerul afacerilor externe", "ministerul de externe"]), ("CSM", ["csm", "consiliul superior al magistraturii"]),
        ("ANM", ["anm", "administratia nationala de meteorologie"]), ("DNA", ["dna", "directia nationala anticoruptie"]), ("DIICOT", ["diicot"]),
        ("PSD", ["psd", "partidul social democrat"]), ("PNL", ["pnl", "partidul national liberal"]), ("USR", ["usr", "uniunea salvati romania"]),
        ("AUR", ["AUR"]), ("UDMR", ["udmr"]), ("SRI", ["sri", "serviciul roman de informatii"]), ("SIE", ["sie", "serviciul de informatii externe"]),
        ("MApN", ["mapn", "ministerul apararii", "ministerul apararii nationale"]), ("MAI", ["MAI", "ministerul afacerilor interne", "ministerul de interne"]),
        ("ISU", ["isu"]), ("IGSU", ["igsu"]), ("DSU", ["dsu", "departamentul pentru situatii de urgenta"]),
        ("ICCJ", ["iccj", "inalta curte de casatie si justitie", "inalta curte"]), ("CNAIR", ["cnair"]), ("CFR", ["cfr"]), ("FMI", ["fmi", "fondul monetar international"]),
        ("ONU", ["onu", "natiunile unite", "organizatia natiunilor unite"]), ("OMS", ["oms", "organizatia mondiala a sanatatii"]),
        ("Uniunea Europeană", ["ue", "uniunea europeana"]), ("Comisia Europeană", ["comisia europeana"]), ("Parlamentul European", ["parlamentul european"]),
        ("Consiliul European", ["consiliul european"]), ("CJUE", ["cjue", "curtea de justitie a uniunii europene"]), ("CEDO", ["cedo"]),
        ("BCE", ["bce", "banca centrala europeana"]), ("Guvernul", ["guvernul", "guvernul romaniei", "executivul"]),
        ("Parlamentul", ["parlamentul", "parlamentul romaniei"]), ("Senatul", ["senatul", "senatul romaniei"]), ("Camera Deputaților", ["camera deputatilor"]),
        ("CSAT", ["csat", "consiliul suprem de aparare a tarii"]), ("Administrația Prezidențială", ["administratia prezidentiala", "palatul cotroceni"]),
        ("Poliția Română", ["politia romana"]), ("Jandarmeria Română", ["jandarmeria romana", "jandarmeria"]), ("Armata Română", ["armata romana", "armata romaniei"]),
        ("Biserica Ortodoxă Română", ["biserica ortodoxa romana", "bor", "patriarhia romana", "patriarhia"]), ("ANRE", ["anre"]), ("ANPC", ["anpc"]),
        ("CNAS", ["cnas"]), ("INS", ["INS", "institutul national de statistica"]), ("BEC", ["bec", "biroul electoral central"]), ("AEP", ["aep"]),
        ("CNA", ["cna"]), ("Curtea de Conturi", ["curtea de conturi"]), ("Avocatul Poporului", ["avocatul poporului"]), ("Metrorex", ["metrorex"]),
        ("Hidroelectrica", ["hidroelectrica"]), ("Romgaz", ["romgaz"]), ("OMV Petrom", ["omv petrom", "petrom"]), ("Tarom", ["tarom"]),
        ("Casa Albă", ["casa alba"]), ("Kremlin", ["kremlin", "kremlinul"]), ("Pentagon", ["pentagon", "pentagonul"]), ("FBI", ["fbi"]), ("CIA", ["cia"]),
        ("UEFA", ["uefa"]), ("FIFA", ["fifa"]), ("FRF", ["frf", "federatia romana de fotbal"]), ("FCSB", ["fcsb"]), ("CFR Cluj", ["cfr cluj"]),
        ("Rapid", ["rapid bucuresti"]), ("Hamas", ["hamas"]), ("Hezbollah", ["hezbollah"]),
    ]

    /// First words that make an institution together with the capitalized words after them.
    /// stem → nominative.
    static let institutionHeads: [String: String] = Dictionary([
        "Ministerul", "Primăria", "Prefectura", "Curtea", "Tribunalul", "Judecătoria", "Parchetul", "Spitalul", "Universitatea", "Agenția",
        "Autoritatea", "Direcția", "Inspectoratul", "Institutul", "Comisia", "Consiliul", "Academia", "Compania", "Federația", "Partidul",
        "Penitenciarul", "Institutul", "Facultatea", "Aeroportul", "Opera", "Teatrul", "Banca", "Garda",
    ].map { (RomanianStemmer.stem($0), $0) }, uniquingKeysWith: { a, _ in a })

    /// Place → spellings beyond its own name.
    static let locations: [(display: String, forms: [String])] = [
        "Alba Iulia", "Arad", "Pitești", "Argeș", "Bacău", "Oradea", "Bihor", "Bistrița", "Bistrița-Năsăud", "Botoșani", "Brașov", "Brăila", "București",
        "Buzău", "Caraș-Severin", "Reșița", "Călărași", "Cluj-Napoca", "Cluj", "Constanța", "Covasna", "Sfântu Gheorghe", "Dâmbovița", "Târgoviște",
        "Craiova", "Dolj", "Galați", "Giurgiu", "Gorj", "Târgu Jiu", "Harghita", "Miercurea Ciuc", "Hunedoara", "Deva", "Ialomița", "Slobozia", "Iași",
        "Ilfov", "Maramureș", "Baia Mare", "Mehedinți", "Drobeta-Turnu Severin", "Târgu Mureș", "Mureș", "Neamț", "Piatra Neamț", "Slatina", "Prahova",
        "Ploiești", "Satu Mare", "Sălaj", "Zalău", "Sibiu", "Suceava", "Teleorman", "Timiș", "Timișoara", "Tulcea", "Vaslui", "Bârlad", "Vâlcea",
        "Râmnicu Vâlcea", "Vrancea", "Focșani", "Otopeni", "Mamaia", "Mangalia", "Sinaia", "Predeal", "Poiana Brașov", "Delta Dunării", "Marea Neagră",
        "Dunărea", "Valea Prahovei", "Transfăgărășan", "Moldova", "Muntenia", "Oltenia", "Dobrogea", "Transilvania", "Banat", "Bucovina",
        "România", "Ucraina", "Kiev", "Harkov", "Odesa", "Crimeea", "Donețk", "Rusia", "Moscova", "Belarus", "Chișinău", "Transnistria", "Bulgaria", "Sofia",
        "Ungaria", "Budapesta", "Serbia", "Belgrad", "Croația", "Slovenia", "Slovacia", "Cehia", "Praga", "Polonia", "Varșovia", "Germania", "Berlin",
        "München", "Austria", "Viena", "Elveția", "Franța", "Paris", "Italia", "Roma", "Milano", "Spania", "Madrid", "Barcelona", "Portugalia", "Lisabona",
        "Belgia", "Bruxelles", "Olanda", "Amsterdam", "Danemarca", "Groenlanda", "Suedia", "Norvegia", "Finlanda", "Estonia", "Letonia", "Lituania",
        "Irlanda", "Londra", "Grecia", "Atena", "Turcia", "Ankara", "Istanbul", "Cipru", "Israel", "Ierusalim", "Gaza", "Palestina", "Liban", "Siria",
        "Irak", "Iran", "Teheran", "Arabia Saudită", "Qatar", "Dubai", "Egipt", "China", "Beijing", "Taiwan", "Japonia", "Tokyo", "Coreea de Nord",
        "Coreea de Sud", "India", "Pakistan", "Afganistan", "Australia", "Canada", "Mexic", "Brazilia", "Argentina", "Venezuela", "Cuba", "Washington",
        "New York", "California", "Florida", "Texas", "Africa", "Asia", "Strasbourg", "Davos", "Geneva", "Haga", "Republica Moldova",
    ].map { ($0, []) } + [
        ("SUA", ["sua", "statele unite", "statele unite ale americii"]), ("Marea Britanie", ["marea britanie", "regatul unit"]),
        ("București", ["capitala"]), ("Emiratele Arabe Unite", ["emiratele arabe unite"]), ("Europa", ["europa"]),
    ]

    /// Given names (folded): what tells "Ilie Bolojan" from "Valea Lungă".
    static let givenNames: Set<String> = Set("""
        adelina adina adrian adriana agnes alain albert alberto alessandro alex alexandra alexandre alexandru alexei alfred ali alin alina alice
        amalia ana anamaria anastasia anca anda andra andre andreea andrea andrei andrew angela angelina anita anna anne annalena anthony anton antonela
        antonia antonio antony arthur aurel aurelia aurora barack barbara barbu bashar beatrice ben benjamin bernard bianca bill bob bogdan
        boris brad brigitte bruno calin camelia camila carla carlos carmen carol carolina catalin catalina catherine cecilia celine cesar charles charlie chris
        christian christine christopher ciprian claudia claudiu clara constantin corina cornel cornelia corneliu cosmin costel costin cristi cristian
        cristiana cristiano cristina cyril dacian damian dan dana daniel daniela daria darius david debora delia demi denis denisa diana diego dimitri dmitri dmitro
        dinu dominic dominique donald dorel dorin dorina doru dragos dumitru ecaterina edi edmond eduard edward elena elon eliza elisabeta elisabeth ella elvira
        emanuel emil emilia emily emma emmanuel enrique erdogan eric erik ernest eugen eugenia eva evelina felicia felix filip florentin florentina
        florian florica florin florina francis francisc francisco franck francois frank friedrich fulvia gabriel gabriela gavril gelu george georges georgeta georgia
        georgiana gerard gerhard gheorghe ghita gica gigi gina giorgia giorgio giovanni giuseppe grigore guy hakan harry helmut henri henry herman horatiu
        horia hugo ian ianis iancu ibrahim igor ileana ilie ilinca ilona ina ines ioan ioana ion ionel ionela ionut irina iulia iulian iuliana iuliu ivan ivo
        jack jacques jake james jan jane janet jannik jason javier jd jean jeff jennifer jens jeremy jerome jessica jim jimmy joao joe johann johannes john johnny
        jonathan jordan jorge jose josep joseph josh juan jude julia julian julien jurgen justin kaja kamala karim karina karl karol kate katherine keir kelemen kelly
        ken kevin kim klaus kristina kylian lamine larisa larry laszlo laura laurent laurentiu lavinia lavrov lee leonard leonardo leonid leontin lia
        liana lidia ligia lilia liliana lindsey lionel lisa liviu livia lorena louis luca lucas lucia lucian luciana ludovic luis luiza luka luminita lula
        madalin madalina magda magdalena maia mahmoud manuel mara marc marcel marcela marco marcos margareta maria marian mariana marie marin marina marine marinel
        mario marius mark marko markus marta martin mary masoud mateo matei matteo matthias maurice max maxim mel melania melinda melissa mette mia michael michel
        michelle miguel mihaela mihai mihail mihnea mike mikhail milan minodora mircea mirela miron miruna mitica mohamed mohammad mohammed monica
        moritz mugur nadia narcis narendra natalia neculai nelu nic nicolae nicolas nicoleta nicu nicusor nigel nikol nikolai noah norbert octav octavian olaf oana
        oleg oleksandr olga olivia olivier olaf olimpia oliver oprea oscar otilia ovidiu ozempic pablo pam patricia patrick paul paula pavel pedro peter petra petre petrisor
        petru petrica philip phil pierre pietro radoslaw radu rafael raluca ramona rareș rares raul razvan rebeca recep remus renate ricardo richard rishi robert
        roberta roberto rodica rodrigo roger roland roman romeo ronald rose roxana ruben rudolf ruxandra ryan sabin sabina samuel sanda sanna sandra sara sarah scott
        sebastian serban serena sergei serghei sergiu sergio sean silvia silviu simion simon simona sorana sorin sorina stefan stefania stelian stephen steve steven
        stoian susan svetlana sylvester taylor tatiana teodor teodora teodorescu theodor theresa thierry thomas tiberiu tim timothy titus tom tony toma traian tudor ursula
        valentin valentina valer valeria valeriu valeriy vali vasile vasilica veronica victor victoria viktor vincent viorel viorica virgil virginia vitali vlad vladimir
        vladut volodimir volodymyr walter warren william xi yair yann yoav yulia zoe zlatan ștefan
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Words written before a name that are not part of it (stemmed).
    static let roles: Set<String> = Set("""
        președintele premierul vicepremierul ministrul ministra primarul senatorul senatoarea deputatul deputata generalul colonelul comisarul procurorul procuroarea
        judecătorul judecătoarea avocatul doctorul medicul profesorul actorul actrița cântărețul cântăreața artistul artista antrenorul fotbalistul jucătorul
        tenismena sportiva regele regina prințul prințesa cancelarul liderul fostul fosta europarlamentarul prefectul secretarul directorul șeful patronul
        omul candidatul candidata jurnalistul jurnalista prezentatorul prezentatoarea vedeta analistul economistul guvernatorul purtătorul scriitorul
        regizorul consilierul consiliera ambasadorul episcopul patriarhul preotul influencerul interlopul milionarul miliardarul inculpatul
        """.split(whereSeparator: \.isWhitespace).map { RomanianStemmer.stem(String($0)) })

    /// People known by one name in headlines (folded) → full name.
    static let knownFigures: [String: String] = [
        "trump": "Donald Trump", "putin": "Vladimir Putin", "zelenski": "Volodimir Zelenski", "zelensky": "Volodimir Zelenski",
        "zelenskyi": "Volodimir Zelenski", "macron": "Emmanuel Macron", "meloni": "Giorgia Meloni", "netanyahu": "Benjamin Netanyahu",
        "erdogan": "Recep Tayyip Erdogan", "bolojan": "Ilie Bolojan", "ciolacu": "Marcel Ciolacu", "iohannis": "Klaus Iohannis",
        "basescu": "Traian Băsescu", "ciuca": "Nicolae Ciucă", "halep": "Simona Halep", "musk": "Elon Musk", "merz": "Friedrich Merz", "starmer": "Keir Starmer",
        "isarescu": "Mugur Isărescu", "grindeanu": "Sorin Grindeanu", "lavrov": "Serghei Lavrov", "zelenska": "Olena Zelenska", "rubio": "Marco Rubio",
    ]

    /// Full names written differently by different outlets (folded) → one form.
    static let personAliases: [String: String] = [
        "volodymyr zelensky": "Volodimir Zelenski", "volodimir zelensky": "Volodimir Zelenski", "volodymyr zelenski": "Volodimir Zelenski",
        "volodymyr zelenskyy": "Volodimir Zelenski", "vladimir zelenski": "Volodimir Zelenski", "recep erdogan": "Recep Tayyip Erdogan",
        "benjamin netaniahu": "Benjamin Netanyahu", "sergei lavrov": "Serghei Lavrov",
    ]

    // MARK: Lookup tables (stemmed words joined by a space)

    struct Entry: Sendable {
        var entity: NamedEntity
        /// Written in capitals only: "AUR" the party, not "aur" the metal.
        var needsCapitals: Bool
        /// Number of words.
        var length: Int
    }

    static let maximumPhrase = 7

    static func key(_ words: some Sequence<String>) -> String { words.map(RomanianStemmer.stem).joined(separator: " ") }

    static let phrases: [String: Entry] = {
        var result: [String: Entry] = [:]
        func add(_ display: String, _ form: String, _ type: EntityType) {
            let words = RomanianText.normalize(form).split(separator: " ").map(String.init)
            let isAllCaps = form.count > 1 && form.allSatisfy(\.isUppercase)
            let entry = Entry(entity: NamedEntity(display, type), needsCapitals: isAllCaps, length: words.count)
            let key = key(words)
            if result[key] == nil { result[key] = entry }
        }
        for item in institutions { for form in item.forms { add(item.display, form, .institution) } }
        for item in locations { for form in item.forms.isEmpty ? [item.display] : item.forms { add(item.display, form, .location) } }
        return result
    }()

    /// First words of a phrase, to skip the lookup for every other word.
    static let phraseStarts: Set<String> = Set(phrases.keys.compactMap { $0.split(separator: " ").first.map(String.init) })
}
