## Stale Cleanup

Stale cleanup is a process to remove unnecessary files and folders created by the toolkit, ensuring that your system remains clean and organized. As an operator, it's essential to understand the rules and best practices for performing a successful stale cleanup.

## Rules for Cleanup
The toolkit only removes processes and folders that it itself started. This means that if you've created a process or folder outside of the toolkit, it will not be removed. The goal is to keep your system clean and avoid accidents.

### Ownership
Ownership is proven by either:
1. Recording the process ID: The process ID is recorded in the command line arguments or environment variables. This ensures that the process can be uniquely identified and removed without risk.
2. Tag: A tag is used to identify the process or folder as belonging to the toolkit. This can be a custom tag that's specific to the toolkit.

### What is Removed
The reap command is used for stale cleanup and will remove:
* Processes started by the toolkit
* Folders created by the toolkit

### What is Never Touched
The reap command will never touch:
* Processes started by the user
* Folders created by the user

### Reporting Instead of Deleting
If you're unsure of the ownership of a process or folder, it's best to report it instead of deleting it. The reap command will output a detailed report instead of removing the item.

## Reporting
When running the reap command, you can opt to report instead of delete by using the -report flag. For example:
reap -report <process/folder_name>
This will generate a report detailing the process or folder, its location, and ownership. You can then review the report and take necessary actions.

## Best Practices
To ensure a smooth stale cleanup process:
1. Always use recorded process IDs or tags to identify ownership.
2. Use the reap command with caution and never use it without proper understanding.
3. Regularly review reports instead of deleting to avoid accidents.
4. Review and verify the report before proceeding with deletion.

## Detailed Report

### Process or Folder
myprocess

* Location: C:\path\to\myprocess
* Process ID: 12345
* Tag: toolkit_process
* Created By: Operator
* Created Date: 2023-02-20

## Example Report

reap -report myprocess

This will output the above report for myprocess.

## Conclusion
Remember, stale cleanup is an essential process to maintain system hygiene. Follow these rules and best practices to perform a successful cleanup and keep your system organized and safe.
