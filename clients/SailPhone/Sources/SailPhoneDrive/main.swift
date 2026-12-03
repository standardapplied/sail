import SailPhoneShell

PhoneApp.make = Drive.shell
PhoneApp.onStarted = { shell in Task { await Drive(shell.window).run() } }
PhoneApp.run()
