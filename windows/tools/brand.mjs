// Set Windows resource strings and icons on the unmodified Electron distribution.
import * as ResEdit from 'resedit'
import fs from 'node:fs'
import path from 'node:path'
const dir = path.resolve(process.argv[2])
const executable = ResEdit.NtExecutable.from(fs.readFileSync(path.join(dir, 'electron.exe')))
const res = ResEdit.NtExecutableResource.from(executable)
const ico = ResEdit.Data.IconFile.from(fs.readFileSync(path.join(dir, 'resources/app/dist/icons/jarvis.ico')))
const entries = ResEdit.Resource.IconGroupEntry.fromEntries(res.entries)
for (const { id, lang } of entries)
  ResEdit.Resource.IconGroupEntry.replaceIconsForResource(
    res.entries,
    id,
    lang,
    ico.icons.map((i) => i.data),
  )
const meta = JSON.parse(fs.readFileSync(path.join(dir, 'resources/app/package.json'), 'utf8'))
for (const vi of ResEdit.Resource.VersionInfo.fromEntries(res.entries)) {
  vi.setFileVersion(meta.version, 1033)
  vi.setProductVersion(meta.version, 1033)
  for (const loc of vi.getAllLanguagesForStringValues())
    vi.setStringValues(loc, {
      FileDescription: 'Jarvis for Windows',
      ProductName: 'Jarvis',
      CompanyName: 'Jarvis contributors',
      OriginalFilename: 'Jarvis.exe',
      InternalName: 'Jarvis',
      LegalCopyright: 'Jarvis contributors and Electron contributors',
      ProductVersion: meta.version,
      FileVersion: meta.version,
    })
  vi.outputToResourceEntries(res.entries)
}
res.outputResource(executable)
fs.writeFileSync(path.join(dir, 'Jarvis.exe'), Buffer.from(executable.generate()), { flag: 'wx' })
