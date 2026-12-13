import { describe, expect, it } from "vitest";
import { t } from "@/lib/i18n";
import {
  currentGroup,
  currentSection,
  currentTab,
  isFocusRoute,
  landingFor,
  navFor,
  drawerGroups,
  hrefEnabled,
  overflowGroups,
  phoneTabs,
  tabsForGroups,
  type GroupKey,
  type NavGroup,
} from "@/lib/nav/nav-model";

const ROLES = ["owner", "admin", "chef", "waiter"] as const;
const ID = "5b0c9f0e-1c1d-4b5e-9d5a-0a1b2c3d4e5f";

// M25b (plan §3.1.2, ADR-030): this list spells out the navigation and was rewritten on purpose for the six groups. Order inside a
// group is the order here. Every gate is the one the href had before M25b, so the only new href is /sicurezza (owner and admin).
// P2-1 B5 adds /doppia-verifica ("Verifica in due passaggi", owner and admin) in Registro, next to /sicurezza, on purpose.
const OWNER_GROUPS: Record<string, string[]> = {
  home: ["/", "/avvisi", "/spingere"],
  // Re-pinned on purpose by «Spesa del mese» (Impostazioni and Registro already hold six sections).
  gestione: ["/fatture", "/pagamenti", "/report/spesa"],
  cucina: ["/cucina", "/produzione", "/magazzino", "/riordino", "/tracciabilita"],
  sala: ["/tavoli", "/prenotazioni", "/menu"],
  // Home-menu cleanup (founder 2026-11-29): the seventh group, owner and admin only, shown inside Altro and never as a tab.
  // Re-pinned on purpose by web push PR B: «Notifiche» (ADR-051) and «Costi fissi» (founder 2026-12-02), owner and admin.
  // Re-pinned on purpose (menu drawer, founder 2026-12-03): «Personale» left Anagrafica for Impostazioni and «Dispositivi» is its own item.
  impostazioni: [
    "/impostazioni/claude",
    "/tavoli/impostazioni",
    "/impostazioni/notifiche",
    "/personale",
    "/dispositivi",
    "/costi/impostazioni",
  ],
  anagrafica: [
    "/anagrafiche/ubicazioni",
    // re-pinned on purpose by fixed costs by cost centre (founder 2026-12-03): «Centri di costo» is a section of /costi/impostazioni, no drawer item.
    "/ricette",
    "/anagrafiche/fornitori",
    "/anagrafiche/ingredienti",
    "/anagrafiche/importa",
  ],
  registro: ["/sicurezza", "/doppia-verifica", "/costi", "/chiusura", "/report", "/registro"],
};

const EXPECTED: Record<(typeof ROLES)[number], Record<string, string[]>> = {
  owner: OWNER_GROUPS,
  // re-pinned on purpose by the Home redesign (founder 2026-12-03): the admin reads alerts like the owner (was home: ["/", "/spingere"]).
  admin: OWNER_GROUPS,
  chef: {
    home: ["/", "/avvisi", "/spingere"],
    cucina: ["/cucina", "/produzione", "/magazzino", "/riordino", "/margini", "/tracciabilita"],
    anagrafica: ["/ricette", "/anagrafiche/ingredienti"],
  },
  waiter: { sala: ["/tavoli", "/prenotazioni"] },
};

// The href sets of main 0f1df68 (plan §2.3, before M25b). "Never widen": each role gets these, plus /sicurezza for owner and admin.
const BEFORE_M25B_OWNER = [
  "/",
  "/avvisi",
  "/spingere",
  "/fatture",
  "/pagamenti",
  "/anagrafiche/fornitori",
  "/cucina",
  "/produzione",
  "/magazzino",
  "/riordino",
  "/ricette",
  "/tavoli",
  "/menu",
  "/chiusura",
  "/report",
  "/costi",
  "/registro",
  "/personale",
  "/anagrafiche/ingredienti",
  "/anagrafiche/ubicazioni",
  "/anagrafiche/importa",
];
const BEFORE_M25B: Record<(typeof ROLES)[number], string[]> = {
  owner: BEFORE_M25B_OWNER,
  // re-pinned on purpose by the Home redesign (founder 2026-12-03): the admin reads alerts like the owner (was: without /avvisi).
  admin: BEFORE_M25B_OWNER,
  chef: [
    "/",
    "/avvisi",
    "/spingere",
    "/cucina",
    "/produzione",
    "/magazzino",
    "/riordino",
    "/ricette",
    "/margini",
    "/anagrafiche/ingredienti",
  ],
  waiter: ["/tavoli"],
};

const asTable = (role: (typeof ROLES)[number]) =>
  Object.fromEntries(navFor(role).map((g) => [g.key, g.sections.map((s) => s.href)]));

describe("navFor", () => {
  it.each(ROLES)("returns exactly the sections of the plan table for the %s", (role) => {
    expect(asTable(role)).toEqual(EXPECTED[role]);
  });

  it.each(ROLES)("keeps the fixed group order for the %s", (role) => {
    const order: GroupKey[] = [
      "home",
      "gestione",
      "cucina",
      "sala",
      "impostazioni",
      "anagrafica",
      "registro",
    ];
    const keys = navFor(role).map((g) => g.key);
    expect(keys).toEqual(order.filter((k) => keys.includes(k)));
  });

  it.each(ROLES)("gives the %s at most 7 groups, 6 sections a group and no empty group", (role) => {
    const groups = navFor(role);
    // 7 since home-menu cleanup (was 6): the Impostazioni group lives inside Altro.
    expect(groups.length).toBeLessThanOrEqual(7);
    for (const group of groups) {
      expect(group.sections.length).toBeGreaterThan(0);
      // The phone row fits 6 pills; a seventh in Anagrafica must be a conscious choice (plan §3.8).
      expect(group.sections.length).toBeLessThanOrEqual(6);
    }
  });

  it.each(ROLES)(
    "never widens what the %s sees (plan §2.3 plus /sicurezza, /doppia-verifica, the Impostazioni links, «Centri di costo» and, in Sala, /prenotazioni)",
    (role) => {
      const hrefs = Object.values(asTable(role)).flat().sort();
      // /prenotazioni (reservations A13) is Sala for owner, admin and waiter, the roles of the day view; the chef never gets it.
      // /tracciabilita (P2-2, Cucina) is for owner, admin and chef, on purpose.
      const extra = [
        ...(role === "owner" || role === "admin"
          ? [
              "/sicurezza",
              "/doppia-verifica",
              "/impostazioni/claude",
              "/tavoli/impostazioni",
              "/impostazioni/notifiche",
              "/costi/impostazioni",
              "/dispositivi",
              "/report/spesa" /* «Spesa del mese», owner and admin, on purpose */,
              // re-pinned on purpose by fixed costs by cost centre (founder 2026-12-03): «Centri di costo» is a section of /costi/impostazioni, no drawer item.
            ]
          : []),
        ...(role === "waiter" ? [] : ["/tracciabilita"]),
        ...(role === "chef" ? [] : ["/prenotazioni"]),
      ];
      expect(hrefs).toEqual([...BEFORE_M25B[role], ...extra].sort());
    },
  );

  it("gives the owner 31 links in seven groups", () => {
    // Re-pinned on purpose by «Spesa del mese» in Gestione (was 30).
    // Re-pinned on purpose by web push PR B (was 27): «Notifiche» and «Costi fissi» in Impostazioni; again (was 29) by the menu drawer's «Dispositivi».
    // Re-pinned on purpose by approval-location and cost centres (was 30): «Centri di costo» in Anagrafica.
    // re-pinned on purpose by fixed costs by cost centre (founder 2026-12-03): «Centri di costo» left the drawer for a section of Costi fissi (was 31).
    expect(Object.values(asTable("owner")).flat()).toHaveLength(31);
    expect(Object.keys(asTable("owner"))).toHaveLength(7);
  });

  it("names no section like a group, so 'Registro' is never both (Home > Home is the one planned pair)", () => {
    for (const role of ROLES) {
      const groups = navFor(role);
      const groupLabels = groups.map((g) => t(g.labelKey));
      // The Home page's own pill reads "Home" under the group "Home" (plan §3.1.2, Q211): the one allowed pair.
      for (const section of groups.flatMap((g) => g.sections).filter((x) => x.href !== "/")) {
        expect(groupLabels, `${role} ${section.href}`).not.toContain(t(section.labelKey));
      }
    }
  });

  it("words the groups and the changed labels in Italian and English", () => {
    expect(navFor("owner").map((g) => t(g.labelKey))).toEqual([
      "Home",
      "Gestione",
      "Cucina",
      "Sala",
      "Impostazioni",
      "Anagrafica",
      "Registro",
    ]);
    expect(navFor("owner").map((g) => t(g.labelKey, {}, "en"))).toEqual([
      "Home",
      "Management",
      "Kitchen",
      "Floor",
      "Settings",
      "Master data",
      "Records",
    ]);
    expect(t("nav.today")).toBe("Home");
    expect(t("nav.audit")).toBe("Attività");
    expect(t("nav.audit", {}, "en")).toBe("Activity");
    expect(t("nav.more")).toBe("Altro");
    expect(t("nav.more", {}, "en")).toBe("More");
    expect(t("nav.notifications")).toBe("Notifiche sul telefono");
    expect(t("menu.open")).toBe("Apri il menu");
    expect(t("nav.safety")).toBe("Sicurezza");
  });

  it("gives the waiter only Sala > Tavoli and Prenotazioni", () => {
    expect(asTable("waiter")).toEqual({ sala: ["/tavoli", "/prenotazioni"] });
  });

  it("gives Prenotazioni (reservations A13) to owner, admin and waiter, in Sala next to Tavoli; never to the chef", () => {
    for (const role of ROLES) {
      const hrefs = Object.values(asTable(role)).flat();
      expect(hrefs.includes("/prenotazioni"), role).toBe(role !== "chef");
    }
    expect(asTable("owner").sala).toEqual(["/tavoli", "/prenotazioni", "/menu"]);
    expect(t("nav.reservations")).toBe("Prenotazioni");
    expect(t("nav.reservations", {}, "en")).toBe("Reservations");
    for (const role of ["owner", "admin", "waiter"] as const) {
      expect(currentSection(role, "/prenotazioni")?.href, role).toBe("/prenotazioni");
      expect(currentGroup(role, "/prenotazioni"), role).toBe("sala");
      expect(currentTab(role, "/prenotazioni"), role).toBe("sala");
    }
    expect(currentSection("waiter", "/prenotazioni")?.labelKey).toBe("nav.reservations");
    expect(currentSection("chef", "/prenotazioni")).toBeNull();
  });

  it("gives the chef no invoices, payables, costs, import, tables or menu", () => {
    const hrefs = Object.values(asTable("chef")).flat();
    for (const forbidden of [
      "/fatture",
      "/pagamenti",
      "/costi",
      "/anagrafiche/importa",
      "/tavoli",
      "/menu",
      "/chiusura",
      "/report",
    ]) {
      expect(hrefs).not.toContain(forbidden);
    }
  });

  it("gives Chiusura (the end of the day, M21) to owner and admin only, in Registro", () => {
    for (const role of ROLES) {
      const hrefs = Object.values(asTable(role)).flat();
      expect(hrefs.includes("/chiusura"), role).toBe(role === "owner" || role === "admin");
    }
    expect(asTable("owner").registro).toContain("/chiusura");
    expect(t("nav.dayClose")).toBe("Chiusura");
    expect(currentSection("owner", "/chiusura")?.href).toBe("/chiusura");
    // M25a: /password is a signed-in page that belongs to no section (it is reached from the account card on Oggi).
    expect(currentSection("owner", "/password")).toBeNull();
    expect(currentSection("admin", "/password")).toBeNull();
    expect(currentGroup("admin", "/chiusura")).toBe("registro");
    expect(currentSection("waiter", "/chiusura")).toBeNull();
  });

  it("gives Report (the KPI reports, M22) to owner and admin only, in Registro next to Chiusura", () => {
    for (const role of ROLES) {
      const hrefs = Object.values(asTable(role)).flat();
      expect(hrefs.includes("/report"), role).toBe(role === "owner" || role === "admin");
    }
    expect(asTable("owner").registro).toContain("/report");
    expect(t("nav.reports")).toBe("Report");
    expect(currentSection("admin", "/report")?.href).toBe("/report");
    expect(currentGroup("owner", "/report")).toBe("registro");
    // M24: the monthly pack is a sub-page of Report, so Report stays the current section.
    expect(currentSection("owner", "/report/mese")?.href).toBe("/report");
    expect(currentSection("admin", "/report/mese")?.href).toBe("/report");
    expect(currentSection("chef", "/report/mese")).toBeNull();
    expect(currentSection("chef", "/report")).toBeNull();
    expect(currentSection("waiter", "/report")).toBeNull();
  });

  // re-pinned on purpose by the Home redesign (founder 2026-12-03): the admin reads alerts like the owner.
  it("gives Margini to the chef only, and Avvisi to everyone but the waiter", () => {
    for (const role of ROLES) {
      const hrefs = Object.values(asTable(role)).flat();
      expect(hrefs.includes("/margini")).toBe(role === "chef");
      expect(hrefs.includes("/avvisi")).toBe(role !== "waiter");
    }
  });

  it("opens each group on its first section", () => {
    for (const role of ROLES) {
      for (const group of navFor(role)) expect(group.landing).toBe(group.sections[0]!.href);
    }
  });

  it("words every group and section in Italian and English", () => {
    for (const group of navFor("owner")) {
      expect(t(group.labelKey).trim()).not.toBe("");
      expect(t(group.labelKey, {}, "en").trim()).not.toBe("");
      for (const section of group.sections) expect(t(section.labelKey).trim()).not.toBe("");
    }
  });

  it("returns nothing for an unknown role", () => {
    expect(navFor("guest" as never)).toEqual([]);
  });
});

describe("currentGroup and currentSection", () => {
  it("marks /dispositivi as Impostazioni > Dispositivi and /personale as Impostazioni > Personale", () => {
    // Re-pinned on purpose (menu drawer, founder 2026-12-03): both left Anagrafica and Home and live in Impostazioni.
    expect(currentGroup("owner", "/dispositivi")).toBe("impostazioni");
    expect(currentSection("owner", "/dispositivi")?.href).toBe("/dispositivi");
    expect(currentSection("owner", "/personale")?.href).toBe("/personale");
  });

  it("marks /costi/ricette/x as Registro > Costi and /costi/impostazioni as Impostazioni > Costi fissi", () => {
    expect(currentGroup("owner", "/costi/ricette/x")).toBe("registro");
    expect(currentSection("owner", "/costi/ricette/x")?.href).toBe("/costi");
    // Re-pinned on purpose by web push PR B (was /costi): the page has its own link now, «Costi fissi» in Impostazioni.
    expect(currentSection("owner", "/costi/impostazioni")?.href).toBe("/costi/impostazioni");
  });

  it("marks the supplier pages and the ingredient list as Anagrafica", () => {
    expect(currentGroup("owner", "/anagrafiche/fornitori/abc")).toBe("anagrafica");
    expect(currentSection("owner", "/anagrafiche/fornitori/abc/estratto-conto")?.href).toBe(
      "/anagrafiche/fornitori",
    );
    expect(currentGroup("owner", "/anagrafiche/ingredienti")).toBe("anagrafica");
  });

  it("marks the invoice quality page as Gestione > Fatture", () => {
    expect(currentSection("owner", "/fatture/qualita")?.href).toBe("/fatture");
    expect(currentGroup("admin", "/pagamenti/x")).toBe("gestione");
  });

  it("marks recipes and their versions as Anagrafica > Ricette, also for the chef", () => {
    expect(currentSection("owner", "/ricette/x/versioni/2")?.href).toBe("/ricette");
    expect(currentGroup("chef", "/ricette/x")).toBe("anagrafica");
    expect(currentSection("owner", "/magazzino/conteggi/critici")?.href).toBe("/magazzino");
    expect(currentSection("owner", "/report/mese")?.href).toBe("/report");
  });

  it("marks /sicurezza for the owner and the admin, not for the chef", () => {
    expect(currentSection("owner", "/sicurezza")?.href).toBe("/sicurezza");
    expect(currentSection("admin", "/sicurezza")?.href).toBe("/sicurezza");
    expect(currentSection("chef", "/sicurezza")).toBeNull();
    expect(currentSection("waiter", "/sicurezza")).toBeNull();
  });

  it("marks Home only on /", () => {
    expect(currentGroup("owner", "/")).toBe("home");
    expect(currentSection("owner", "/")?.href).toBe("/");
    expect(currentSection("owner", "/fatture")?.href).toBe("/fatture");
  });

  it("marks no section on /altro or /password", () => {
    expect(currentSection("owner", "/altro")).toBeNull();
    expect(currentSection("owner", "/password")).toBeNull();
  });

  it("marks the sub-pages of a section as that section", () => {
    expect(currentSection("owner", "/tavoli/impostazioni")?.href).toBe("/tavoli");
    expect(currentSection("chef", "/magazzino/conteggi")?.href).toBe("/magazzino");
    expect(currentSection("chef", "/riordino/fornitori")?.href).toBe("/riordino");
  });

  it("returns null for a path the role has no section for", () => {
    expect(currentGroup("chef", "/pagamenti")).toBeNull();
    expect(currentSection("chef", "/pagamenti")).toBeNull();
    expect(currentGroup("waiter", "/fatture")).toBeNull();
    expect(currentGroup("owner", "/impostazioni/dati-di-prova")).toBeNull();
  });

  it("marks exactly one section per path", () => {
    for (const role of ROLES) {
      for (const group of navFor(role)) {
        for (const section of group.sections) {
          const hits = navFor(role)
            .flatMap((g) => g.sections)
            .filter((s) => currentSection(role, section.href)?.href === s.href);
          expect(hits).toHaveLength(1);
        }
      }
    }
  });
});

describe("Comande (M19, /cucina)", () => {
  it.each(["owner", "admin", "chef"] as const)(
    "is the first section of Cucina for the %s",
    (role) => {
      const cucina = navFor(role).find((g) => g.key === "cucina")!;
      expect(cucina.sections[0]!.href).toBe("/cucina");
      expect(t(cucina.sections[0]!.labelKey)).toBe("Comande");
      // The group tab leads to the tickets.
      expect(cucina.landing).toBe("/cucina");
    },
  );

  it("is not a section of the waiter", () => {
    expect(navFor("waiter").flatMap((g) => g.sections.map((s) => s.href))).not.toContain("/cucina");
    expect(currentSection("waiter", "/cucina")).toBeNull();
  });

  it("marks /cucina as Cucina > Comande for the chef", () => {
    expect(currentGroup("chef", "/cucina")).toBe("cucina");
    expect(currentSection("chef", "/cucina")?.href).toBe("/cucina");
  });

  it("is not a focus route: the chef keeps the navigation (the way back and Esci)", () => {
    expect(isFocusRoute("/cucina")).toBe(false);
    expect(isFocusRoute("/cucina/")).toBe(false);
  });
});

describe("isFocusRoute", () => {
  it("is true for a comanda and a count in progress", () => {
    expect(isFocusRoute(`/tavoli/${ID}`)).toBe(true);
    expect(isFocusRoute(`/tavoli/${ID}/`)).toBe(true);
    expect(isFocusRoute("/tavoli/comanda")).toBe(true);
    expect(isFocusRoute("/tavoli/comanda/")).toBe(true);
    expect(isFocusRoute(`/magazzino/conteggi/${ID}`)).toBe(true);
  });

  it("is false for the pages around them", () => {
    for (const path of [
      "/",
      "/tavoli",
      "/tavoli/impostazioni",
      "/tavoli/comandaa",
      "/tavoli/comanda/extra",
      "/magazzino/conteggi",
      "/magazzino/conteggi/critici",
      `/magazzino/conteggi/${ID}/scostamenti`,
      `/magazzino/${ID}`,
      `/produzione/${ID}`,
    ]) {
      expect(isFocusRoute(path), path).toBe(false);
    }
  });
});

describe("landingFor", () => {
  it("sends the waiter to the tables and everyone else to Home", () => {
    expect(landingFor("waiter")).toBe("/tavoli");
    for (const role of ["owner", "admin", "chef"] as const) expect(landingFor(role)).toBe("/");
  });
});

describe("Da spingere (M23)", () => {
  it("is in Home for the owner, the admin and the chef, never for the waiter", () => {
    for (const role of ROLES) {
      const oggi =
        navFor(role)
          .find((g) => g.key === "home")
          ?.sections.map((s) => s.href) ?? [];
      expect(oggi.includes("/spingere"), role).toBe(role !== "waiter");
    }
    expect(t("nav.push")).toBe("Da spingere");
    expect(t("nav.push", {}, "en")).toBe("To push");
    expect(currentSection("chef", "/spingere")?.href).toBe("/spingere");
    expect(currentGroup("owner", "/spingere")).toBe("home");
    expect(currentSection("waiter", "/spingere")).toBeNull();
  });
});

describe("phoneTabs (plan §3.1.4)", () => {
  const pairs = (role: (typeof ROLES)[number]) => phoneTabs(role).map((tab) => [tab.key, tab.href]);

  it.each(["owner", "admin"] as const)(
    "gives the %s four tabs and no Altro (menu drawer, founder 2026-12-03)",
    (role) => {
      // Re-pinned on purpose: the fifth tab, «Altro», became the ☰ drawer; its groups are `drawerGroups`.
      expect(pairs(role)).toEqual([
        ["home", "/"],
        ["gestione", "/fatture"],
        ["cucina", "/cucina"],
        ["sala", "/tavoli"],
      ]);
      expect(drawerGroups(role).map((g) => g.key)).toEqual([
        "impostazioni",
        "anagrafica",
        "registro",
      ]);
      expect(overflowGroups(role).map((g) => g.key)).toEqual([
        "impostazioni",
        "anagrafica",
        "registro",
      ]);
    },
  );

  it("gives the chef three tabs and an empty drawer", () => {
    expect(pairs("chef")).toEqual([
      ["home", "/"],
      ["cucina", "/cucina"],
      ["anagrafica", "/ricette"],
    ]);
    expect(overflowGroups("chef")).toEqual([]);
  });

  it("gives the waiter one tab (Sala, with two sections) and no overflow", () => {
    expect(pairs("waiter")).toEqual([["sala", "/tavoli"]]);
    expect(overflowGroups("waiter")).toEqual([]);
  });

  it("flattens the owner's drawer links to the 18 of Impostazioni, Anagrafica and Registro, in model order", () => {
    expect(overflowGroups("owner").flatMap((g) => g.sections.map((s) => s.href))).toEqual([
      ...OWNER_GROUPS.impostazioni!,
      ...OWNER_GROUPS.anagrafica!,
      ...OWNER_GROUPS.registro!,
    ]);
  });

  it("leaves a group out of the bar (into the drawer) only above five groups", () => {
    const groups = (n: number): NavGroup[] =>
      navFor("owner")
        .filter((g) => g.key !== "impostazioni")
        .slice(0, n);
    expect(tabsForGroups(groups(5)).map((tab) => tab.key)).toEqual([
      "home",
      "gestione",
      "cucina",
      "sala",
      "anagrafica",
    ]);
    expect(tabsForGroups(groups(4)).map((tab) => tab.key)).toEqual([
      "home",
      "gestione",
      "cucina",
      "sala",
    ]);
    expect(tabsForGroups(groups(6)).map((tab) => tab.key)).toEqual([
      "home",
      "gestione",
      "cucina",
      "sala",
    ]);
    expect(drawerGroups("owner").map((g) => g.key)).toEqual([
      "impostazioni",
      "anagrafica",
      "registro",
    ]);
  });

  it("never makes Impostazioni a tab, for any role", () => {
    for (const role of ROLES) {
      expect(phoneTabs(role).map((tab) => tab.key)).not.toContain("impostazioni");
    }
    expect(currentTab("owner", "/impostazioni/claude")).toBeNull();
    expect(currentSection("owner", "/impostazioni/claude")?.labelKey).toBe("nav.claude");
    expect(t("nav.claude")).toBe("Collegamento a Claude");
  });

  it("gives the chef and the waiter no Impostazioni", () => {
    for (const role of ["chef", "waiter"] as const) {
      expect(navFor(role).map((g) => g.key)).not.toContain("impostazioni");
      expect(currentSection(role, "/impostazioni/claude")).toBeNull();
    }
  });

  it("returns nothing for an unknown role", () => {
    expect(phoneTabs("guest" as never)).toEqual([]);
  });
});

describe("Verifica in due passaggi (P2-1 B5)", () => {
  it("is in the nav of the owner and the admin, labelled in Italian", () => {
    for (const role of ["owner", "admin"] as const) {
      const section = currentSection(role, "/doppia-verifica");
      expect(section?.href).toBe("/doppia-verifica");
      expect(t(section!.labelKey)).toBe("Verifica in due passaggi");
      expect(section?.group).toBe("registro");
    }
  });

  it("is not in the nav of the chef or the waiter", () => {
    for (const role of ["chef", "waiter"] as const) {
      expect(currentSection(role, "/doppia-verifica")).toBeNull();
      expect(navFor(role).flatMap((g) => g.sections.map((s) => s.href))).not.toContain(
        "/doppia-verifica",
      );
    }
  });

  it("sits in the drawer on the phone (no tab), like /sicurezza", () => {
    expect(currentTab("owner", "/doppia-verifica")).toBeNull();
  });
});

describe("currentTab", () => {
  it("is no tab for pages in the drawer groups and for /altro (the drawer is not a tab)", () => {
    for (const path of [
      "/chiusura",
      "/anagrafiche/fornitori/x/estratto-conto",
      "/dispositivi",
      "/altro",
      "/sicurezza",
    ]) {
      expect(currentTab("owner", path), path).toBeNull();
    }
  });

  it("is the group for pages in a direct group", () => {
    expect(currentTab("owner", "/fatture/qualita")).toBe("gestione");
    expect(currentTab("owner", "/")).toBe("home");
    expect(currentTab("owner", "/tavoli/impostazioni")).toBe("sala");
  });

  it("is null outside the nav and for /altro", () => {
    expect(currentTab("owner", "/impostazioni/dati-di-prova")).toBeNull();
    expect(currentTab("chef", "/altro")).toBeNull();
    expect(currentTab("waiter", "/altro")).toBeNull();
  });

  it("is the chef's own tab for Anagrafica pages", () => {
    expect(currentTab("chef", "/ricette/x")).toBe("anagrafica");
    expect(currentTab("chef", "/anagrafiche/ingredienti")).toBe("anagrafica");
  });
});

describe("Tracciabilità (P2-2)", () => {
  it("is the last pill of Cucina for the owner, the admin and the chef (six for the chef), never for the waiter", () => {
    for (const role of ROLES) {
      const cucina =
        navFor(role)
          .find((g) => g.key === "cucina")
          ?.sections.map((s) => s.href) ?? [];
      expect(cucina.includes("/tracciabilita"), role).toBe(role !== "waiter");
      if (role !== "waiter") expect(cucina.at(-1), role).toBe("/tracciabilita");
    }
    const chef = navFor("chef").find((g) => g.key === "cucina")!;
    expect(chef.sections).toHaveLength(6);
    expect(t("nav.trace")).toBe("Tracciabilità");
    expect(t("nav.trace", {}, "en")).toBe("Traceability");
  });

  it("marks the lot, batch and plate pages as Cucina > Tracciabilità; the waiter has no section", () => {
    for (const role of ["owner", "admin", "chef"] as const) {
      for (const path of [
        "/tracciabilita",
        "/tracciabilita/lotto/x",
        `/tracciabilita/produzione/${ID}`,
        `/tracciabilita/piatto/${ID}`,
      ]) {
        expect(currentSection(role, path)?.href, `${role} ${path}`).toBe("/tracciabilita");
        expect(currentGroup(role, path)).toBe("cucina");
      }
    }
    expect(currentSection("waiter", "/tracciabilita/lotto/x")).toBeNull();
  });

  it("is not a focus route", () => {
    expect(isFocusRoute("/tracciabilita")).toBe(false);
    expect(isFocusRoute(`/tracciabilita/lotto/${ID}`)).toBe(false);
  });
});

// SP5 (plan §3 point 4): /api/me.features hides the screens of a switched-off module. Convenience only; the API and Postgres refuse anyway.
describe("features (SP5)", () => {
  const hrefs = (groups: NavGroup[]) => groups.flatMap((g) => g.sections.map((s) => s.href));
  const ALL = [
    "core",
    "invoices",
    "invoices.extraction",
    "costing",
    "payables",
    "stock",
    "alerts",
    "production",
    "orders",
    "kitchen",
    "offline",
    "day_close",
    "reports",
    "push_forecast",
    "exports",
    "reservations",
    "weight_sales",
    "connector",
    "demo_data",
    "multi_venue",
  ];

  it("without a features list nothing is hidden (an old cached /api/me reply)", () => {
    for (const role of ROLES) expect(navFor(role, undefined)).toEqual(navFor(role));
  });

  it("with every feature the menu is the same as with none given", () => {
    for (const role of ROLES) expect(hrefs(navFor(role, ALL))).toEqual(hrefs(navFor(role)));
  });

  it("hides the screens of a module that is off, and keeps the core ones", () => {
    const features = ALL.filter((k) => k !== "reservations" && k !== "costing" && k !== "stock");
    const owner = hrefs(navFor("owner", features));
    expect(owner).not.toContain("/prenotazioni");
    expect(owner).not.toContain("/costi");
    expect(owner).not.toContain("/magazzino");
    expect(owner).not.toContain("/impostazioni/centri-di-costo");
    expect(owner).toContain("/tavoli");
    expect(owner).toContain("/ricette");
    expect(owner).toContain("/personale");
  });

  it("drops a group that is left with no screen, and the tabs and drawer follow", () => {
    // Re-pinned on purpose by «Spesa del mese» (Gestione, costing): costing goes too, so Gestione is empty.
    const features = ALL.filter((k) => k !== "invoices" && k !== "payables" && k !== "costing");
    expect(navFor("owner", features).map((g) => g.key)).not.toContain("gestione");
    expect(phoneTabs("owner", features).map((t) => t.key)).not.toContain("gestione");
    expect(hrefs(drawerGroups("owner", features))).not.toContain("/fatture");
  });

  it("a page of a hidden module is no longer the current section", () => {
    const features = ALL.filter((k) => k !== "reservations");
    expect(currentSection("owner", "/prenotazioni", ALL)?.href).toBe("/prenotazioni");
    expect(currentSection("owner", "/prenotazioni", features)).toBeNull();
    expect(currentTab("owner", "/prenotazioni", features)).toBeNull();
  });

  it("the waiter keeps the tables when only the orders-free modules are off", () => {
    expect(hrefs(navFor("waiter", ["core", "orders"]))).toContain("/tavoli");
    expect(hrefs(navFor("waiter", ["core"]))).not.toContain("/tavoli");
  });

  it("hrefEnabled answers for Home's actions: a module link follows its feature, any other link is offered", () => {
    expect(hrefEnabled("/prenotazioni", ["core"])).toBe(false);
    expect(hrefEnabled("/prenotazioni", ["reservations"])).toBe(true);
    expect(hrefEnabled("/prenotazioni")).toBe(true);
    expect(hrefEnabled("/qualcosa-di-nuovo", ["core"])).toBe(true);
  });

  it("hrefEnabled matches by section prefix: sub-pages and query strings follow their module", () => {
    const off = (k: string) => ALL.filter((f) => f !== k);
    for (const [href, key] of [
      ["/produzione/nuova", "production"],
      ["/produzione/personale", "production"],
      ["/magazzino/conteggi", "stock"],
      ["/magazzino/avvio", "stock"],
      ["/magazzino?azione=spreco", "stock"],
      ["/fatture", "invoices"],
      ["/tavoli", "orders"],
      ["/costi/impostazioni", "costing"],
    ] as const) {
      expect(hrefEnabled(href, off(key)), href).toBe(false);
      expect(hrefEnabled(href, ALL), href).toBe(true);
    }
    expect(hrefEnabled("/magazzinox", off("stock"))).toBe(true);
    expect(hrefEnabled("/", ["core"])).toBe(true);
  });
});
