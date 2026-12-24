# Swedish A2 (SFI Kurs C) Progression for a Dialogue-Based Adult Learning App

## Introduction

This progression builds an adult learner from **study-experienced beginner (A1+ / SFI Kurs C entry)** to **solid CEFR A2 / official SFI Kurs C completion**, handing off cleanly into the app's existing **B1** course (`A2 → B1`).

In Sweden, **SFI Kurs C** (specifically *Studieväg 3*) is the foundation course for educated adult newcomers and is widely mapped to **CEFR A2**. Completing Kurs C means being able to handle clear, everyday Swedish across four life domains defined by Skolverket: **everyday life (*vardagsliv*), society (*samhällsliv*), studies (*studieliv*), and work (*arbetsliv*)**. By the end of this 16-week course, the learner can introduce themselves and their background, describe home and family, talk about Swedish traditions and past experiences, handle school, healthcare, consumer, and workplace communication, express and motivate opinions, give practical advice, and take part in simple two-way conversations on familiar topics.

This progression is grounded directly in the official **Skolverket SFI Kurs C *Kunskapskrav*** (SKOLFS 2017:91) and the complete 7-module curriculum of **Komvux Malmö SFI Kurs C** documented in [SFI_Kurs_C_Curriculum_Summary.md](../SFI_C/SFI_Kurs_C_Curriculum_Summary.md). Classroom-specific formats that do not fit a mobile dialogue app (such as 250-word essays, formal diagram analysis, or isolated phonetics drills) are intentionally **not** forced into the app; instead, the exact grammar, vocabulary, discourse frames, and real-life scenarios behind them are woven naturally into realistic adult dialogues, listening, comprehension, translation, and speaking practice.

---

## Key Learning Principles

- **Real-life Swedish adult scenarios first:** Every week centers on concrete situations newcomers actually face in Sweden — introducing themselves, describing an apartment, celebrating *midsommar* or *Lucia*, reading a school message, calling *vårdcentralen*, cancelling an *abonnemang*, paying a bill, messaging a manager when sick or late, and discussing work or study plans.
- **Strict, spiral grammar gating:** Each week introduces one clear main grammar target while recycling earlier structures. Earlier lessons strictly avoid unintroduced grammar (e.g., no *perfekt* or fronted *bisatser* in Stage 1), keeping daily JSON `allowed_supporting_grammar` and `avoid_grammar` boundaries clean and predictable.
- **Chunks and discourse frames over isolated word lists:** Vocabulary is taught inside reusable adult Swedish chunks (*Vad jobbar du med?*, *Jag skulle vilja boka en tid*, *Enligt min mening…*, *Å ena sidan… å andra sidan…*, *Det beror på…*), so learners internalize both meaning and Swedish word order together.
- **Implicit exposure to SFI C communication genres and pronunciation:** Without turning the app into an essay or phonetics workbook, dialogues naturally model SFI C's core communicative patterns (impersonal *man* for customs, *preteritum* storytelling, weighing pros and cons, giving tips to a visiting friend, summarizing a story or short news item) and naturally embed high-frequency words containing key Swedish sounds (*hårda/mjuka vokaler*, `o/u`, `y/å`, `sje`-, `tje`-, `ng`-, and `j`-ljud, plus word stress/*betoning*).
- **One focused outcome per day:** Each of the 112 daily lessons targets one communicative goal, one primary grammar focus, one thematic vocabulary cluster, one comprehension focus, and one short translation/production focus — matching the exact JSON architecture used in the B1 and B2 courses.

---

## Progressive Grammar Syllabus (A1+ → A2 / SFI Kurs C)

The grammar sequence mirrors official SFI Kurs C and gates complexity cleanly across Stages 1–3, leaving Stage 4 for mixed consolidation:

1. **Core Main Clauses, Questions & Time Basics (Week 1):** Present tense (*presens*) in simple subject-verb main clauses, yes/no and wh-questions (*Vad, Var, Varifrån, Vilka, Hur, När*), personal pronouns, main-clause negation (*inte* after the verb), and **ordinal numbers & dates** (*ordningstal och datum*).
2. **Nouns & Spatial Basics (Week 2):** **Substantiv** (`en`/`ett`, singular/plural, indefinite/definite forms: *en lägenhet, lägenheten, rum, rummen*), `det finns` / `det är`, and everyday place prepositions.
3. **Adjectives & Possession (Week 3):** Indefinite **adjective inflection** (*en snäll syster, ett stort hus, trevliga grannar*), **possessive pronouns** (*min/mitt/mina, din/ditt/dina, hans, hennes, vår, deras*), and basic genitive (*Marias bror*).
4. **Coordinating Clauses (Week 4):** Linking main clauses (**huvudsats + huvudsats**) with *och, men, eller, så, för* while keeping reliable main-clause word order.
5. **General Statements & Definite Adjectives (Week 5):** **Impersonal *man*** for general customs and facts (*Man firar midsommar i juni*; *Man brukar ge presenter*) and **definite adjective forms** (*den blå kappan, det stora bröllopet*).
6. **Past Narration & Relative Clauses (Week 6):** **Preteritum** (regular groups + high-frequency irregular verbs: *var, hade, gick, kom, åt, såg, gjorde, fick, blev*) for completed past events, plus the relative subordinator ***som*** (*en fest som var jättetrevlig*).
7. **Swedish V2 Inversion & Sentence Adverbs (Week 7):** **Rak vs. omvänd ordföljd** after fronted time/place expressions (*På måndag börjar kursen*; *I skolan lär vi oss svenska*) and main-clause **satsadverbial** placement (*inte, alltid, ofta, ibland, aldrig*).
8. **Opinion/Thought Verbs & Simple *att*-Clauses (Week 8):** Contrasting ***tycka, tänka, tro, veta*** and introducing simple *att*-clauses (*Jag tycker att…, Jag tror att…, Jag vet att…*).
9. **Subordinate Clauses & Subordinate *inte* (Weeks 9–10):** **Huvudsats + bisats** using core subordinators (*eftersom, för att, när, om, att*) with correct subordinate clause word order (*inte* before the verb: *…eftersom jag inte mår bra*), paired with SFI C argumentation frames (*Jag anser att…, Enligt min mening…, Å ena sidan… å andra sidan…, Det beror på…*).
10. **Present Perfect, Modals & Reflexives (Week 11):** **Perfekt (`har + supinum`)** and contrasting **perfekt vs. preteritum** (*Jag har betalat räkningen* vs. *Jag betalade den igår*); **hjälpverb + infinitiv** (*kan, ska, vill, måste, får, borde*), **hjälpverbet *brukar***, **hjälpverb i preteritum** (*kunde, skulle, ville, måste*), and everyday **reflexiva pronomen** (*lära sig, röra på sig, skada sig*).
11. **Fronted Subordinate Clauses & Sentence Variety (Week 12):** **Att börja med bisats → omvänd ordföljd i huvudsatsen** (*Eftersom jag är sjuk, stannar jag hemma*; *När jag bodde i mitt hemland, jobbade jag som…*) and **variera fundamentet** (starting with *subjekt*, *tid*, *bisats*, or *plats*), integrating present, past, perfect, and future plans (*ska / vill / planerar att*).
12. **Mixed Automatic Control (Weeks 13–16):** No heavy new grammar; integrated retrieval across everyday services, stories/news, opinion/advice exchanges, and SFI C–level conversations.

> **Intentionally deferred to B1 (SFI D):** Passive voice (*-s* / *bli*), *pluskvamperfekt*, hypothetical second conditionals (*om… skulle*), participles as adjectives, formal relative pronouns (*vilken/vars*), and complex multi-clause chains.

---

## Thematic Vocabulary & Communicative Functions

All seven official SFI Kurs C thematic modules are represented across the course:

- **Presentation & Daily Routine:** *heta, komma från, modersmål, gift, sambo, singel, barn, yrke, vakna, äta frukost, åka till jobbet, plugga, laga mat, lägga sig, datum, ordningstal.*
- **Home, Rooms & Family:** *bostad, lägenhet, villa, hyra, balkong, sovrum, badrum, kök, vardagsrum, granne, familjeträd, släkting, syskon, utseende, egenskaper, snäll, lugn, glad, trevlig, fredagsmys.*
- **Swedish Traditions & Celebrations:** *högtid, tradition, fira, midsommar, Lucia, jul, nyår, Nobeldagen, bröllop, vigsel, fest, gäst, bjuda in, present, tidigare erfarenhet.*
- **School, Education & Study Skills:** *utbildning, grundskola, gymnasium, SFI, lärare, klasskamrat, schema, betyg, lapp, meddelande, sms, studieteknik, uttal, betoning, tålamod, motivation, våga, krångligt, procent, de flesta, vanligast.*
- **Health, Healthcare & Wellbeing:** *må bra/dåligt, ha ont, förkyld, feber, sjukdom, vårdcentral, boka tid, sjukanmäla sig, apotek, recept, medicin, kropp, immunförsvar, hjärta, hjärna, motion, vardagsmotion, gå på gym, jogga, stark, svag, hälsosam, ohälsosam, skada sig.*
- **Consumer Life, Digital Habits & Local Advice:** *konsument, privatekonomi, betala räkning, faktura, abonnemang, avsluta, kundens rättigheter, kvitto, tillgodokvitto, rea, prisjämförelse, spara, rekommendera, tips, råd, fördel, nackdel, distraktion, visa respekt, sätta på/stänga av mobilen, nödsituation.*
- **Work, Careers, Stories & News:** *arbeta i Sverige, yrke, arbetsplats, kollega, erfarenhet, heltid, deltid, lönespecifikation, komma sent, gå hem tidigt, framtidsplaner, ansökan, nyhet, artikel, huvudperson, miljö, handling, konflikt, budskap.*

**Core communicative functions developed across Stages 1–4:**
introduce yourself and ask personal questions; describe a daily routine; describe your home, family, and people's traits; connect simple ideas; explain cultural customs and habits; narrate a past event or celebration; handle practical school, healthcare, and workplace messages; express thoughts, beliefs, and opinions with reasons; discuss pros and cons; solve everyday consumer problems; give friendly tips and advice; talk about past work/studies and future plans; retell a story or short news item; and sustain a two-way conversation by asking follow-up questions and clarifying when you don't understand.

---

## Four-Stage Progression Plan

### Stage 1: Foundations — Everyday Life, Family & Home (Weeks 1–4)
- **Level band:** A1+ → Early A2 *(SFI Kurs C Moduls 1 & 2)*
- **Goal:** Build reliable control of present-tense Swedish, basic nouns, adjectives, possessives, and simple clause joining in familiar personal and home contexts.
- **Main grammar targets:** *presens*, basic V2 & questions, main-clause *inte*, *ordningstal & datum*, *substantiv* (`en`/`ett`, singular/plural, definite/indefinite), indefinite *adjektiv*, *possessiva pronomen* & genitive, coordinating conjunctions (*och, men, eller, så, för*).
- **Themes:** Personal background, daily routine, rooms & housing, family & describing an important person, everyday free time & *fredagsmys*.
- **Complexity cap:** Short sentences, clear standard Swedish, high repetition, no past-tense narration and no subordinate clauses.

### Stage 2: Past Experiences, Swedish Culture & School Life (Weeks 5–8)
- **Level band:** Core A2 *(SFI Kurs C Moduls 3 & 4)*
- **Goal:** Move beyond present-tense routines into cultural explanations, past-tense storytelling, confident V2 inversion, and simple opinion/summary exchanges.
- **Main grammar targets:** impersonal *man*, definite *adjektivets former*, *preteritum* (regular + core irregulars), relative *som*, *rak vs. omvänd ordföljd* (V2 after time/place), main-clause *satsadverbial* (*inte, alltid, ofta*), *tycka/tänka/tro/veta* + simple *att*-clauses.
- **Themes:** Swedish holidays & weddings, retelling a memorable party/event, school & adult education messages, study habits, everyday survey facts & comparisons.
- **Complexity cap:** Short-to-medium sentences; one main clause plus at most a simple *som*- or *att*-clause; no *perfekt* yet.

### Stage 3: Health, Consumer Life & Work in Sweden (Weeks 9–12)
- **Level band:** Upper A2 / SFI Kurs C Mastery *(SFI Kurs C Moduls 5, 6 & 7)*
- **Goal:** Handle practical adult interactions in Swedish society — healthcare, wellbeing, argumentation, personal finance, consumer rights, and work/career discussions — using subordinate clauses, *perfekt*, modals, and fronted *bisatser*.
- **Main grammar targets:** *huvudsats + bisats* (*eftersom, för att, när, om, att*) with subordinate *inte*, opinion/argumentation frames, *perfekt* vs. *preteritum*, *hjälpverb* (+ infinitive, *brukar*, past modals), everyday *reflexiva pronomen*, fronted *bisatser* (*Eftersom…, [verb] [subjekt]*), and *variera fundamentet*.
- **Themes:** Calling *vårdcentralen*, pharmacy, sick leave, exercise & phone habits (pros/cons), subscriptions, bills, consumer rights, giving city/travel tips, working in Sweden, payslips, lateness/absence, and career plans.
- **Complexity cap:** Natural A2+ connected turns combining two clauses; still avoids passive voice, *pluskvamperfekt*, and hypothetical *skulle*.

### Stage 4: Consolidation, Fluency & SFI C Readiness (Weeks 13–16)
- **Level band:** Solid A2 → Ready for B1 / SFI D
- **Goal:** Stabilize all SFI Kurs C grammar and vocabulary under more natural everyday dialogues so the learner can navigate real Swedish life and SFI C–level conversations comfortably without freezing.
- **Main grammar targets:** No new heavy grammar — mixed retrieval of V2 inversion, *presens/preteritum/perfekt/framtid*, *hjälpverb*, *bisatser*, fronted *bisatser*, impersonal *man*, and opinion/advice frames.
- **Themes:** Practical services & bookings (hostel/travel/events), talking about stories/books/news, giving advice & debating everyday pros/cons, and integrated SFI C capstone dialogues (personal experience narration + balanced two-way discussion).

---

## Stage-by-Stage Weekly Breakdown (16 Weeks)

### Stage 1: Foundations — Everyday Life, Family & Home

**Week 1 — Introductions, Background & Daily Routine** *(SFI C Modul 1)*
- **Grammar focus:** *Presens* in simple main clauses, yes/no and wh-questions, personal pronouns, main-clause *inte*, and *ordningstal och datum*.
- **Scenarios:** Meeting someone new at SFI or a neighborhood course, sharing background/languages/family status/job, talking through a normal weekday from morning to evening, checking dates and birthdays.
- **End-of-week outcome:** Introduce yourself fluently in short connected exchanges and describe what you do on a typical day.

**Week 2 — Nouns, Rooms & Describing Where You Live** *(SFI C Moduls 1–2)*
- **Grammar focus:** *Substantiv* (`en`/`ett`, singular/plural, indefinite/definite forms), `det finns` / `det är`, basic location prepositions (*i, på, bredvid, nära*).
- **Scenarios:** Showing or describing an apartment (*olika rum: sovrum, badrum, kök, vardagsrum*), asking about rent, balcony, laundry room, and neighborhood facilities, comparing two small flats simply.
- **End-of-week outcome:** Describe your home and rooms accurately using definite and plural noun forms.

**Week 3 — Family, Relationships & Describing People** *(SFI C Modul 2)*
- **Grammar focus:** Indefinite *adjektiv* agreement (*en/ett/plural*), *possessiva pronomen* (*min/mitt/mina, din, hans, hennes, vår, deras*), and basic genitive (*min systers man*).
- **Scenarios:** Talking about family members (*familjeträd*), describing a close friend or important person's appearance (*utseende*) and personality (*egenskaper*), discussing everyday family life and family changes (*när en familj splittras* in approachable adult terms).
- **End-of-week outcome:** Describe an important person in your life and talk about family relationships clearly.

**Week 4 — Connecting Ideas, Free Time & *Fredagsmys*** *(SFI C Modul 2)*
- **Grammar focus:** Coordinating conjunctions (**huvudsats + huvudsats**: *och, men, eller, så, för*) + consolidating main-clause word order and Stage 1 nouns/adjectives/possessives.
- **Scenarios:** Planning a relaxed Friday evening (*fredagsmys*), grocery shopping for snacks, talking about favorite seasons and weekend routines, and briefly chatting about a simple book or show (*vem den handlar om*, *var den utspelar sig*).
- **End-of-week outcome:** Link everyday statements with *och/men/eller/så* without losing main-clause word order.

---

### Stage 2: Past Experiences, Swedish Culture & School Life

**Week 5 — Swedish Traditions, Holidays & General Customs** *(SFI C Modul 3)*
- **Grammar focus:** Impersonal ***man*** for general statements and cultural customs + definite *adjektivets former* (*den stora festen, det svenska vädret, de fina traditionerna*).
- **Scenarios:** Explaining how *midsommar*, *Lucia*, *jul*, *nyår*, and *Nobeldagen* are celebrated in Sweden; comparing wedding customs (*bröllop / vigsel*) between Sweden and one's home country; using everyday holiday greetings (*Hur säger man?*).
- **End-of-week outcome:** Explain a tradition or custom clearly using impersonal *man* and accurate adjective forms.

**Week 6 — Past Experiences (*Preteritum*) & Adding Detail with *som*** *(SFI C Modul 3)*
- **Grammar focus:** *Preteritum* (regular + high-frequency irregular verbs) for completed past events + relative clauses with ***som***.
- **Scenarios:** Telling a friend or colleague about a special party or celebration (*När, Var, Vilka, Vad gjorde ni*), sharing what happened on a recent weekend or shopping trip, describing people and places using *som* (*en restaurang som låg vid havet*).
- **End-of-week outcome:** Narrate a concrete past experience in *preteritum* and add descriptive details with *som*.

**Week 7 — School, Education & Inverted Word Order (*Omvänd ordföljd*)** *(SFI C Modul 4)*
- **Grammar focus:** *Rak vs. omvänd ordföljd* (V2 inversion after fronted time/place expressions) + main-clause *satsadverbial* (*inte, alltid, ofta, ibland, aldrig*).
- **Scenarios:** Understanding how Swedish school & adult education work (*grundskola, gymnasium, SFI*), reacting to a note or SMS from a child's school or teacher (*en lapp, ett sms, meddelanden från skolan*), discussing a practical scheduling problem, and briefly recalling one's own school days (*min skoltid*).
- **End-of-week outcome:** Start sentences naturally with time/place expressions using V2 inversion and place *inte* accurately in main clauses.

**Week 8 — Study Habits, Opinions & Everyday Comparisons** *(SFI C Modul 4)*
- **Grammar focus:** Contrasting ***tycka, tänka, tro, veta*** + simple *att*-clauses (*Jag tycker att…, Jag tror att…, Jag vet att…*); present tense for summarizing tips and facts.
- **Scenarios:** Sharing study tips for learning Swedish (*studera bättre, tålamod, motivation, uttal, betoning*), summarizing key advice for a classmate, and reacting casually to everyday facts/survey numbers (*procent, de flesta, vanligast, minst* — e.g., languages, habits, or favorite foods).
- **End-of-week outcome:** Distinguish *tycka/tänka/tro/veta* naturally and summarize simple advice or everyday facts in your own words.

---

### Stage 3: Health, Consumer Life & Work in Sweden

**Week 9 — Health, Healthcare & Calling in Sick** *(SFI C Modul 5)*
- **Grammar focus:** **Huvudsats + bisats** with *eftersom, för att, när, om, att*, introducing **subordinate-clause *inte* placement** (*…eftersom jag inte mår bra*).
- **Scenarios:** Describing symptoms (*ha ont, feber, förkyld*), calling *vårdcentralen* to book an appointment, talking to a pharmacist at *apotek*, calling or messaging work/school to report illness (*hemma från jobbet, sjukanmäla sig*).
- **End-of-week outcome:** Communicate clearly about health with a workplace, school, pharmacy, or clinic using basic subordinate clauses.

**Week 10 — Exercise, Lifestyle & Arguing Pros and Cons** *(SFI C Modul 5)*
- **Grammar focus:** Consolidating *huvudsats + bisats* (*eftersom, när, om*) + SFI C opinion & argumentation chunks (*Jag anser att…, Enligt min mening…, Å ena sidan… å andra sidan…, Det beror på…*).
- **Scenarios:** Talking about why exercise and *vardagsmotion* matter (*immunförsvar, hjärta, hjärna, stark/svag, hälsosam*), debating pros and cons of mobile phones in daily life and classrooms (*distraktion, visa respekt, nödsituation*), and discussing what makes learning Swedish easy or hard (*krångligt, våga, tålamod*).
- **End-of-week outcome:** Express and justify a clear opinion with reasons, examples, and at least one balanced pro/con contrast.

**Week 11 — Consumer Life, Finances & Friendly Advice (*Perfekt* & *Hjälpverb*)** *(SFI C Modul 6)*
- **Grammar focus:** **Perfekt (`har + supinum`)** and **perfekt vs. preteritum**; **hjälpverb + infinitiv** (*kan, ska, vill, måste, får, borde*), ***brukar***, past modals (*kunde, skulle, ville, måste*), and everyday **reflexiva pronomen** (*lära sig, röra på sig, skada sig*).
- **Scenarios:** Paying bills and managing a simple budget (*privatekonomi, betala räkningar*), cancelling a phone/gym subscription (*avsluta ett abonnemang*), asking about returns/store credit and consumer rights (*kvitto, tillgodokvitto, kundens rättigheter*), and giving practical tips to a friend visiting your Swedish city for the first time.
- **End-of-week outcome:** Handle common Swedish consumer situations, choose accurately between *perfekt* and *preteritum*, and give helpful advice using modal verbs.

**Week 12 — Work in Sweden, Careers & Fronted *Bisatser*** *(SFI C Modul 7)*
- **Grammar focus:** **Att börja med bisats → omvänd ordföljd i huvudsatsen** (*Eftersom…, [verb] [subjekt]*; *När…, [verb] [subjekt]*; *Om…, [verb] [subjekt]*) + **variera fundamentet** (*subjekt / tid / bisats / plats*) + combining past experience (*preteritum/perfekt*) with future plans (*ska / vill / planerar att*).
- **Scenarios:** Talking about working in Sweden (*yrken och egenskaper*), checking a payslip (*lönespecifikation*) with a colleague or HR, letting a manager know you will be late or must leave early (*meddela att du kommer sent / måste gå hem*), and discussing past jobs/studies and next career steps.
- **End-of-week outcome:** Discuss work/study background and future plans smoothly, varying sentence openings including fronted subordinate clauses.

---

### Stage 4: Consolidation, Fluency & SFI C Readiness

**Week 13 — Everyday Services, Travel & Practical Info** *(Nationellt prov C themes)*
- **Focus:** Mixed recycling of V2, *perfekt vs. preteritum*, *hjälpverb*, and *bisatser* across practical public-life situations modeled on Skolverket's Kurs C exam tasks: checking hostel/hotel prices and automated phone info (*vandrarhem*), picking local free events or courses, confirming booking details, and describing a short trip (where you went, what you did, what was good and bad).

**Week 14 — Stories, Books, News & Swedish Society** *(SFI C *Boksamtal* & *Nyhet*)*
- **Focus:** Natural dialogues summarizing and reacting to a story, book, film, or short Swedish news piece (*huvudperson, miljö, handling, konflikt, budskap; Boken handlar om…, Boken utspelar sig…*), retelling key events in *preteritum*, reading "between the lines" (*mellan raderna*), and sharing personal reactions on accessible everyday societal themes (*skola, arbete, lika villkor, traditioner*).

**Week 15 — Advising, Comparing & Balanced Discussions** *(Integrated Moduls 5–7)*
- **Focus:** Fluent retrieval of advice-giving, comparison, and pros/cons exchanges across health, consumer choices, study habits, and work-life balance. Actively recycles impersonal *man*, *brukar*, *tycka/tänka/tro*, fronted *bisatser*, and discourse frames (*Enligt min mening…, Å ena sidan… å andra sidan…, Det beror på…*).

**Week 16 — Integrated SFI C Capstone & Bridge to B1**
- **Focus:** No new grammar. Cumulative dialogues mirroring **Skolverket Kurs C *Kunskapskrav*** and *Nationellt prov C* spoken interaction: narrating a meaningful personal experience in connected turns, holding a balanced two-way discussion on what is important in everyday life (*vad som är viktigt* — family, health, work, free time, learning Swedish), asking follow-up questions, clarifying misunderstandings, and keeping the conversation moving. Prepares the learner for a smooth entry into **B1 Stage 1**.

---

## Guidance for Converting to 112 Daily Lesson Brief JSONs

Follow the exact JSON schema and 7-day weekly spiral used in `Materials/Lessons/B1/Lesson_brief_JSONs` and `Materials/Lessons/B2/Lesson_brief_JSONs`:

- **File naming & IDs:** `A2_Stage_{1..4}_Week_{1..4}_Day_{1..7}.json` with `id: "a2_stage_{s}_week_{w}_day_{d}"` and `course_position.level`:
  - Stage 1: `"A1+"` (Weeks 1–2) → `"A2"` (Weeks 3–4)
  - Stage 2: `"A2"`
  - Stage 3: `"A2+"`
  - Stage 4: `"A2+"`
- **Speakers:** Every dialogue is between Anna and Erik only, as in B1 and B2; the Generator and lesson audio accept no other speakers.
- **Recommended 7-day weekly arc:**
  - **Day 1:** Core dialogue introducing the week's main situation, active vocabulary, and target grammar naturally.
  - **Day 2:** Second dialogue in the same theme from a fresh angle (different setting or speaker role) reinforcing the grammar.
  - **Day 3:** Grammar-focused everyday dialogue highlighting a key contrast (e.g., *en* vs. *ett*, *rak* vs. *omvänd ordföljd*, *perfekt* vs. *preteritum*, main vs. subordinate *inte*).
  - **Day 4:** Practical interaction / problem-solving dialogue (asking questions, confirming details, handling a snag) with strong translation-quiz alignment.
  - **Day 5:** Slightly longer or less scaffolded dialogue on a sister sub-topic from the same SFI C module (e.g., pharmacy after *vårdcentralen*, payslip after work schedules).
  - **Day 6:** Narrative, advice, or opinion dialogue encouraging fuller connected turns (retelling, giving tips, or weighing pros and cons).
  - **Day 7:** Weekly spiral review combining the week's grammar with one earlier theme/grammar target so Stage 4 feels natural rather than abrupt.
- **Strict grammar boundaries:** Every JSON's `allowed_supporting_grammar` must only list structures introduced in the current or earlier weeks, and `avoid_grammar` must explicitly block unintroduced structures (especially *perfekt* before Week 11, *bisatser* before Week 9 except *som* in Week 6 and simple *att* in Week 8, and passive/*pluskvamperfekt*/second conditionals across the entire A2 course).

---

## SFI Kurs C Coverage Audit Matrix

| Official SFI Kurs C Element (Source: Classroom, Site & *Handledning kurs C*) | Covered In |
| --- | --- |
| **Modul 1: Presentation** (self-intro, *en vanlig dag*, *ordningstal och datum*, *substantiv*) | Stage 1, Weeks 1–2 |
| **Modul 2: Familj och bostad** (rooms/housing, *familjeträd*, *utseende & egenskaper*, *adjektiv*, *possessiva pronomen*, *och/men*, *fredagsmys*) | Stage 1, Weeks 2–4 |
| **Modul 3: Traditioner** (*midsommar, Lucia, jul, nyår, Nobeldagen, bröllop/fest*, impersonal *man*, *adjektivets former*, *preteritum*, *som*) | Stage 2, Weeks 5–6 |
| **Modul 4: Skola och utbildning** (Swedish school, *lapp/sms/meddelanden*, *min skoltid*, *studera bättre*, *omvänd ordföljd*, *inte*, *tycka/tänka/tro/veta*, everyday stats/comparisons) | Stage 2, Weeks 7–8 |
| **Modul 5: Hälso- och friskvård** (*vårdcentralen, apotek, sjukanmälan*, *motion/vardagsmotion*, *fördelar & nackdelar*, *huvudsats + bisats*, argumentation frames) | Stage 3, Weeks 9–10 |
| **Modul 6: Konsument** (*privatekonomi, betala räkningar, avsluta abonnemang, kundens rättigheter, tillgodokvitto*, tips to a friend, *perfekt vs. preteritum*, *hjälpverb / brukar*, *reflexiva pronomen*) | Stage 3, Week 11 |
| **Modul 7: Arbete** (*arbeta i Sverige, yrken & egenskaper, lönespecifikation, meddela sent/gå hem*, past work & future plans, *börja med bisats*, *variera fundamentet*, news reflection) | Stage 3, Week 12 & Stage 4, Week 14 |
| **Reading/Story Vocabulary** (*huvudperson, miljö, handling, konflikt, budskap, mellan raderna*) | Stage 1, Week 4 & Stage 4, Week 14 |
| **Nationellt prov Kurs C Themes & Interaction** (hostel/prices, local events/trips, personal experience monologue, two-way discussion on *vad som är viktigt*) | Stage 4, Weeks 13–16 |
| **Skolverket *Kunskapskrav* Domains** (*vardags-, samhälls-, studie- och arbetsliv*) | All 4 Stages (Weeks 1–16) |
