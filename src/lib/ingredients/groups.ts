/**
 * The fixed groups of stock items (founder 2026-12-12), as the keys of `ingredient.stock_group`. The names shown are
 * the i18n messages `ingredientGroup.<key>`; null is «Da assegnare». Order = the order on screen.
 */
export const INGREDIENT_GROUPS = [
  "carne_pesce",
  "latticini",
  "ortofrutta",
  "dispensa",
  "dolci",
  "bevande",
  "vino_alcolici",
  "altro",
] as const;
export type IngredientGroup = (typeof INGREDIENT_GROUPS)[number];

/** The groups whose items are usually bought for resale: a suggestion pre-ticks «Bevanda», a person confirms it. */
export const DRINK_GROUPS: readonly IngredientGroup[] = ["bevande", "vino_alcolici"];

// Order matters: the first group with a matching word wins. Tinned tomatoes and vinegar are caught as pantry first
// («pomodori pelati», «aceto di vino»), then drinks before food («succo di pomodoro» is a drink).
const RULES: readonly [IngredientGroup, readonly string[]][] = [
  ["dispensa", ["aceto", "pelati", "passata", "polpa di pomodoro", "concentrato"]],
  [
    "bevande",
    [
      "coca",
      "cola",
      "fanta",
      "sprite",
      "acqua",
      "succo",
      "succhi",
      "lemonsoda",
      "oransoda",
      "tonica",
      "chinotto",
      "aranciata",
      "gassosa",
      "the freddo",
      "te freddo",
      "bibita",
      "bibite",
    ],
  ],
  [
    "vino_alcolici",
    [
      "vino",
      "chianti",
      "brunello",
      "montepulciano",
      "prosecco",
      "spumante",
      "amaro",
      "grappa",
      "birra",
      "limoncello",
      "vermouth",
      "liquore",
      "gin",
      "vodka",
      "rum",
      "whisky",
      "sangiovese",
    ],
  ],
  [
    "dolci",
    [
      "torta",
      "souffle",
      "soufflé",
      "gelato",
      "cheesecake",
      "tiramisu",
      "tiramisù",
      "semifreddo",
      "panna cotta",
      "crostata",
      "biscotti",
      "cantucci",
    ],
  ],
  [
    "carne_pesce",
    [
      "manzo",
      "vitello",
      "suino",
      "maiale",
      "pollo",
      "tacchino",
      "agnello",
      "cinghiale",
      "salsiccia",
      "salsicce",
      "prosciutto",
      "pancetta",
      "guanciale",
      "lardo",
      "salame",
      "bresaola",
      "carne",
      "macinato",
      "bistecca",
      "fiorentina",
      "pesce",
      "tonno",
      "salmone",
      "baccala",
      "baccalà",
      "gamberi",
      "acciughe",
      "alici",
      "vongole",
      "cozze",
      "polpo",
      "calamari",
      "anatra",
      "coniglio",
      "trippa",
      "lampredotto",
    ],
  ],
  [
    "latticini",
    [
      "latte",
      "panna",
      "burro",
      "pecorino",
      "parmigiano",
      "grana",
      "mozzarella",
      "ricotta",
      "mascarpone",
      "formaggio",
      "gorgonzola",
      "stracchino",
      "yogurt",
      "uova",
      "uovo",
      "scamorza",
      "burrata",
    ],
  ],
  [
    "ortofrutta",
    [
      "zucchine",
      "zucchina",
      "pomodori",
      "pomodoro fresco",
      "pomodorini",
      "insalata",
      "lattuga",
      "rucola",
      "patate",
      "patata",
      "cipolla",
      "cipolle",
      "aglio",
      "carote",
      "carota",
      "sedano",
      "melanzane",
      "peperoni",
      "spinaci",
      "cavolo",
      "cavolo nero",
      "funghi",
      "porcini",
      "carciofi",
      "basilico",
      "prezzemolo",
      "rosmarino",
      "salvia",
      "limoni",
      "limone",
      "arance",
      "mele",
      "pere",
      "frutta",
      "verdura",
      "fragole",
      "frutti di bosco",
    ],
  ],
  [
    "dispensa",
    [
      "farina",
      "olio",
      "pelati",
      "passata",
      "polpa",
      "pasta",
      "spaghetti",
      "penne",
      "pici",
      "tagliatelle",
      "pappardelle",
      "riso",
      "sale",
      "zucchero",
      "caffe",
      "caffè",
      "pepe",
      "legumi",
      "fagioli",
      "ceci",
      "lenticchie",
      "pane",
      "lievito",
      "cacao",
      "miele",
      "conserva",
      "capperi",
      "olive",
    ],
  ],
];

/** Lower case, no accents, every run of non-letters as one space, padded so a word can be matched whole. */
function normalise(text: string): string {
  return ` ${text
    .toLowerCase()
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/[^a-z0-9]+/g, " ")
    .trim()} `;
}

const NORMALISED_RULES = RULES.map(
  ([group, words]) => [group, words.map((word) => normalise(word))] as const,
);

/**
 * A group for a product description by simple keyword rules (no AI call): a word matches whole, case and accents
 * ignored. null = no suggestion. A suggestion is only ever pre-filled for a person to confirm, never applied.
 */
export function suggestGroup(description: string): IngredientGroup | null {
  const text = normalise(description);
  if (text.trim() === "") return null;
  for (const [group, words] of NORMALISED_RULES) {
    if (words.some((word) => text.includes(word))) return group;
  }
  return null;
}

/** Whether a suggestion for this group should pre-tick «Bevanda» (still for a person to confirm). */
export function suggestsDrink(group: IngredientGroup | null): boolean {
  return group !== null && DRINK_GROUPS.includes(group);
}
