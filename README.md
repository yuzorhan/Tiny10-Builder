Tiny10Builder

Tiny10Builder is a PowerShell script that creates an extremely lightweight Windows 10 ISO by removing unnecessary apps, packages, services, and system components.

What it does

* Removes preinstalled Windows apps and bloatware.
* Removes Microsoft Edge and WebView.
* Removes OneDrive setup files.
* Removes Windows Recovery Environment (WinRE).
* Reduces the WinSxS component store to save disk space.
* Applies registry tweaks to reduce background features and services.
* Disables Windows Update.
* Disables Microsoft Defender.
* Supports Windows 10 x64 and ARM64.
* Supports both install.wim and install.esd.
* Optionally enables .NET Framework 3.5.
* Automatically builds a bootable ISO using oscdimg.exe.

Important

This is a heavily stripped-down Windows 10 build. Some Windows features, applications, installers, and updates may not work.

Recommended for: Testing, virtual machines, and lightweight Windows experiments.

Not recommended for: Daily use or computers containing important personal data.
