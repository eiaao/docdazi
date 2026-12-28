// A filter of the file tree: what is chosen in the funnel. Which files it shows is decided by filter.rs.

/** The types in the menu's order, with their names. Which files belong to which: file_types.json. */
export const typeNames = { documents: 'Documentos', tables: 'Tablas', code: 'Código fuente', pictures: 'Imágenes', pdf: 'PDF', media: 'Audio y vídeo' };

export const noFilter = { types: [], extensions: [], rule: '', regex: false, hidden: [] };

export const isOn = ({ types, extensions, rule, hidden }) => !!(types.length || extensions.length || rule.trim() || hidden.length);

/** Only what filters, without the name of a saved one. */
export const contentOf = ({ types, extensions, rule, regex, hidden }) => ({ types, extensions, rule, regex, hidden });

const texts = (value) => Array.isArray(value) && value.every((item) => typeof item === 'string');
const isFilter = (value) => texts(value?.types) && value.types.every((type) => Object.hasOwn(typeNames, type)) && texts(value.extensions) && texts(value.hidden)
  && typeof value.rule === 'string' && typeof value.regex === 'boolean';

/** The two preferences: the user's own filters, and what each folder uses: `{ saved: name }` or a filter of its own. */
export const isSavedFilters = (value) => Array.isArray(value) && value.every((filter) => typeof filter?.name === 'string' && isFilter(filter));
export const isFolderFilters = (value) => !!value && typeof value === 'object' && Object.values(value).every((used) => typeof used?.saved === 'string' || isFilter(used));

export const flip = (list, item) => (list.includes(item) ? list.filter((other) => other !== item) : [...list, item]);

/** The preferences once `filter` is saved in place of the one named `from` (null: a new one); folders that use it follow. */
export function withSaved({ savedFilters, folderFilters }, filter, from) {
  const at = savedFilters.findIndex(({ name }) => name === from);
  return {
    savedFilters: at < 0 ? [...savedFilters, filter] : savedFilters.with(at, filter),
    folderFilters: Object.fromEntries(Object.entries(folderFilters).map(([path, used]) => [path, from !== null && used.saved === from ? { saved: filter.name } : used])),
  };
}

/** Once the one of that name is gone. What a folder shows does not change: it keeps the contents as its own. */
export function withoutSaved({ savedFilters, folderFilters }, name) {
  const gone = contentOf(savedFilters.find((filter) => filter.name === name));
  return {
    savedFilters: savedFilters.filter((filter) => filter.name !== name),
    folderFilters: Object.fromEntries(Object.entries(folderFilters).map(([path, used]) => [path, used.saved === name ? gone : used])),
  };
}
