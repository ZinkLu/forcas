export interface LicenseCollectorPlugin {
  name: string;
  apply: "build";
}

export function licenseCollectorPlugin(manifestPath: string | undefined): LicenseCollectorPlugin;
