# 3y64xw: the installer country prompt (option C), real terminal

Recorded with expect on a pty, driving the installer questions (installinput.Ask with the terminal line prompt) built from this branch. Host time zone America/Cancun, so with no domain signal the suggestion is Mexico.

## 1. A wrong code is refused with the nearest match, ?king filters, then a three-letter code

```

  How will people reach StatBus?
    development: testing on this computer only
    standalone: this computer serves the public website on ports 80 and 443
    private: another web server forwards visitors to StatBus
  Deployment mode (development/standalone/private) [standalone]: 
  The web address people will use. For local testing, use local.statbus.org.
  Domain name []: statbus.example.org
  Which country does this installation serve? Type its two-letter code, its three-letter code or its name, or ? for the list.
  Suggested from this computer's time zone America/Cancun (Mexico); press Enter to accept it.
  Country [mx]: uk
  uk is not a country StatBus knows. Did you mean gb (United Kingdom of Great Britain and Northern Ireland), ua (Ukraine), ck (Cook Islands)? Type the code or name, or ? for the list.
  Country [mx]: ?king
  Countries matching king:
    gb United Kingdom of Great Britain and Northern Ireland
  Country [mx]: gbr
  gbr is United Kingdom of Great Britain and Northern Ireland (gb). Press Enter to confirm [gb]: 
CADDY_DEPLOYMENT_MODE=standalone
SITE_DOMAIN=statbus.example.org
DEPLOYMENT_SLOT_NAME=United Kingdom of Great Britain and Northern Ireland
DEPLOYMENT_SLOT_CODE=gb
```

## 2. The domain suggestion, accepted with Enter

```

  How will people reach StatBus?
    development: testing on this computer only
    standalone: this computer serves the public website on ports 80 and 443
    private: another web server forwards visitors to StatBus
  Deployment mode (development/standalone/private) [standalone]: 
  The web address people will use. For local testing, use local.statbus.org.
  Domain name []: no.statbus.org
  Which country does this installation serve? Type its two-letter code, its three-letter code or its name, or ? for the list.
  Suggested from the domain no.statbus.org (Norway); press Enter to accept it.
  Country [no]: 
  no is Norway (no). Press Enter to confirm [no]: 
CADDY_DEPLOYMENT_MODE=standalone
SITE_DOMAIN=no.statbus.org
DEPLOYMENT_SLOT_NAME=Norway
DEPLOYMENT_SLOT_CODE=no
```

## 3. A name, case-insensitive

```

  How will people reach StatBus?
    development: testing on this computer only
    standalone: this computer serves the public website on ports 80 and 443
    private: another web server forwards visitors to StatBus
  Deployment mode (development/standalone/private) [standalone]: 
  The web address people will use. For local testing, use local.statbus.org.
  Domain name []: statbus.example.org
  Which country does this installation serve? Type its two-letter code, its three-letter code or its name, or ? for the list.
  Suggested from this computer's time zone America/Cancun (Mexico); press Enter to accept it.
  Country [mx]: uganda
  uganda is Uganda (ug). Press Enter to confirm [ug]: 
CADDY_DEPLOYMENT_MODE=standalone
SITE_DOMAIN=statbus.example.org
DEPLOYMENT_SLOT_NAME=Uganda
DEPLOYMENT_SLOT_CODE=ug
```

## 4. ? lists every country in columns

```

  How will people reach StatBus?
    development: testing on this computer only
    standalone: this computer serves the public website on ports 80 and 443
    private: another web server forwards visitors to StatBus
  Deployment mode (development/standalone/private) [standalone]: 
  The web address people will use. For local testing, use local.statbus.org.
  Domain name []: statbus.example.org
  Which country does this installation serve? Type its two-letter code, its three-letter code or its name, or ? for the list.
  Suggested from this computer's time zone America/Cancun (Mexico); press Enter to accept it.
  Country [mx]: ?
  The 251 countries StatBus knows (code and name):
    af Afghanistan             gh Ghana                   pk Pakistan
    ax Åland Islands           gi Gibraltar               pw Palau
    al Albania                 gr Greece                  ps Palestine, State of
    dz Algeria                 gl Greenland               pa Panama
    as American Samoa          gd Grenada                 pg Papua New Guinea
    ad Andorra                 gp Guadeloupe              py Paraguay
    ao Angola                  gu Guam                    pe Peru
    ai Anguilla                gt Guatemala               ph Philippines
    aq Antarctica              gg Guernsey                pn Pitcairn
    ag Antigua and Barbuda     gn Guinea                  pl Poland
    ar Argentina               gw Guinea-Bissau           pt Portugal
    am Armenia                 gy Guyana                  pr Puerto Rico
    aw Aruba                   ht Haiti                   qa Qatar
    au Australia               hm Heard Island and McDonald Islands  re Réunion
    at Austria                 va Holy See                ro Romania
    az Azerbaijan              hn Honduras                ru Russian Federation
    bs Bahamas                 hk Hong Kong               rw Rwanda
    bh Bahrain                 hu Hungary                 bl Saint Barthélemy
    bd Bangladesh              is Iceland                 sh Saint Helena, Ascension and Tristan da Cunha
    bb Barbados                in India                   kn Saint Kitts and Nevis
    by Belarus                 id Indonesia               lc Saint Lucia
    be Belgium                 ir Iran (Islamic Republic of)  mf Saint Martin (French part)
    bz Belize                  iq Iraq                    pm Saint Pierre and Miquelon
    bj Benin                   ie Ireland                 vc Saint Vincent and the Grenadines
    bm Bermuda                 im Isle of Man             ws Samoa
    bt Bhutan                  il Israel                  sm San Marino
    bo Bolivia (Plurinational State of)  it Italy                   st Sao Tome and Principe
    bq Bonaire, Sint Eustatius and Saba  jm Jamaica                 sa Saudi Arabia
    ba Bosnia and Herzegovina  jp Japan                   sn Senegal
    bw Botswana                je Jersey                  rs Serbia
    bv Bouvet Island           jo Jordan                  sc Seychelles
    br Brazil                  kz Kazakhstan              sl Sierra Leone
    io British Indian Ocean Territory  ke Kenya                   sg Singapore
    bn Brunei Darussalam       ki Kiribati                sx Sint Maarten (Dutch part)
    bg Bulgaria                kp Korea (the Democratic People's Republic of)  sk Slovakia
    bf Burkina Faso            kr Korea (the Republic of)  si Slovenia
    bi Burundi                 kw Kuwait                  sb Solomon Islands
    cv Cabo Verde              kg Kyrgyzstan              so Somalia
    kh Cambodia                la Lao People's Democratic Republic  za South Africa
    cm Cameroon                lv Latvia                  gs South Georgia and the South Sandwich Islands
    ca Canada                  lb Lebanon                 ss South Sudan
    ky Cayman Islands          ls Lesotho                 es Spain
    cf Central African Republic  lr Liberia                 lk Sri Lanka
    td Chad                    ly Libya                   sd Sudan
    cl Chile                   li Liechtenstein           sr Suriname
    cn China                   lt Lithuania               sj Svalbard and Jan Mayen
    cx Christmas Island        lu Luxembourg              se Sweden
    cc Cocos (Keeling) Islands  mo Macao                   ch Switzerland
    co Colombia                mk Republic of North Macedonia  sy Syrian Arab Republic
    km Comoros                 mg Madagascar              tw Taiwan (Province of China)
    cd Congo (the Democratic Republic of the)  mw Malawi                  tj Tajikistan
    cg Congo                   my Malaysia                tz Tanzania, United Republic of
    ck Cook Islands            mv Maldives                th Thailand
    cr Costa Rica              ml Mali                    tl Timor-Leste
    ci Côte d'Ivoire           mt Malta                   tg Togo
    hr Croatia                 mh Marshall Islands        tk Tokelau
    cu Cuba                    mq Martinique              to Tonga
    cw Curaçao                 mr Mauritania              tt Trinidad and Tobago
    cy Cyprus                  mu Mauritius               tn Tunisia
    cz Czechia                 yt Mayotte                 tr Turkey
    dk Denmark                 mx Mexico                  kk Turkish Republic of Northern Cyprus / Kuzey Kıbrıs Türk Cumhuriyeti
    dj Djibouti                fm Micronesia (Federated States of)  tm Turkmenistan
    dm Dominica                md Moldova (the Republic of)  tc Turks and Caicos Islands
    do Dominican Republic      mc Monaco                  tv Tuvalu
    ec Ecuador                 mn Mongolia                ug Uganda
    eg Egypt                   me Montenegro              ua Ukraine
    sv El Salvador             ms Montserrat              ae United Arab Emirates
    gq Equatorial Guinea       ma Morocco                 gb United Kingdom of Great Britain and Northern Ireland
    er Eritrea                 mz Mozambique              un United Nations
    ee Estonia                 mm Myanmar                 um United States Minor Outlying Islands
    sz Eswatini                na Namibia                 us United States of America
    et Ethiopia                nr Nauru                   uy Uruguay
    fk Falkland Islands (the) [Malvinas]  np Nepal                   uz Uzbekistan
    fo Faroe Islands           nl Netherlands             vu Vanuatu
    fj Fiji                    nc New Caledonia           ve Venezuela (Bolivarian Republic of)
    fi Finland                 nz New Zealand             vn Viet Nam
    fr France                  ni Nicaragua               vg Virgin Islands (British)
    gf French Guiana           ne Niger                   vi Virgin Islands (U.S.)
    pf French Polynesia        ng Nigeria                 wf Wallis and Futuna
    tf French Southern Territories  nu Niue                    eh Western Sahara
    ga Gabon                   nf Norfolk Island          ye Yemen
    gm Gambia                  mp Northern Mariana Islands  zm Zambia
    ge Georgia                 no Norway                  zw Zimbabwe
    de Germany                 om Oman
  Country [mx]: ET
  ET is Ethiopia (et). Press Enter to confirm [et]: 
CADDY_DEPLOYMENT_MODE=standalone
SITE_DOMAIN=statbus.example.org
DEPLOYMENT_SLOT_NAME=Ethiopia
DEPLOYMENT_SLOT_CODE=et
```

## 5. Development still invents a code

```

  How will people reach StatBus?
    development: testing on this computer only
    standalone: this computer serves the public website on ports 80 and 443
    private: another web server forwards visitors to StatBus
  Deployment mode (development/standalone/private) [standalone]: development
  The web address people will use. For local testing, use local.statbus.org.
  Domain name []: local.statbus.org
  A name people will recognize in the web interface. A development installation may invent one.
  Display name [StatBus]: 
  A short lowercase name for this installation, used in container names. A development installation may invent one.
  Deployment code (short, lowercase) [local]: local
CADDY_DEPLOYMENT_MODE=development
SITE_DOMAIN=local.statbus.org
DEPLOYMENT_SLOT_NAME=StatBus
DEPLOYMENT_SLOT_CODE=local
```
