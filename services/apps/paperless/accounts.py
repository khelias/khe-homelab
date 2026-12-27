"""The group `pere`, the workspace agent's user and what each may do.

How to run it: docs/operational-notes.md#paperless. It sets the rights to exactly
these and prints the agent's token.

The agent's limits are SECURITY.md's ("Automated writers"). Not on the list on
purpose: workflows, since an action in one can delete, mail or send documents.
Every document is the admin's, so the agent cannot change who sees its own uploads.
"""

from django.contrib.auth.models import Group, Permission, User
from django.db import transaction
from rest_framework.authtoken.models import Token

from documents.models import (
    Correspondent,
    DocumentType,
    StoragePath,
    Tag,
    UiSettings,
    Workflow,
    WorkflowAction,
    WorkflowTrigger,
)

LABELS = ("tag", "correspondent", "documenttype", "storagepath", "customfield", "note")
WORKFLOW = "Uus dokument on pere ja Claude'i oma"


def rights(verbs, models):
    codenames = [f"{verb}_{model}" for verb in verbs for model in models]
    found = Permission.objects.filter(
        content_type__app_label="documents", codename__in=codenames
    )
    if found.count() != len(codenames):
        raise SystemExit("a right in the list is not in this Paperless version")
    return set(found)


superusers = list(User.objects.filter(is_superuser=True))
if [user.username for user in superusers] != ["admin"]:
    raise SystemExit("the superusers are not admin alone: find out who else is one")
admin = superusers[0]

with transaction.atomic():
    family, _ = Group.objects.get_or_create(name="pere")
    family.permissions.set(
        rights(("view", "add", "change"), ("document",))
        | rights(("view", "add", "change", "delete"), LABELS)
        | rights(("view", "add", "change"), ("uisettings",))
    )

    agent, created = User.objects.get_or_create(username="claude")
    if created:
        agent.set_unusable_password()
    agent.is_staff = agent.is_superuser = False
    agent.save()
    agent.groups.clear()
    agent.user_permissions.set(rights(("view", "add", "change"), ("document", *LABELS)))

    # Made anew each time, so a change here or in the page does not linger.
    for old in Workflow.objects.filter(name=WORKFLOW):
        old.triggers.all().delete()
        old.actions.all().delete()
        old.delete()
    workflow = Workflow.objects.create(name=WORKFLOW)
    workflow.triggers.add(
        WorkflowTrigger.objects.create(
            type=WorkflowTrigger.WorkflowTriggerType.DOCUMENT_ADDED
        )
    )
    action = WorkflowAction.objects.create(
        type=WorkflowAction.WorkflowActionType.ASSIGNMENT, assign_owner=admin
    )
    action.assign_view_groups.add(family)
    action.assign_change_groups.add(family)
    action.assign_view_users.add(agent)
    action.assign_change_users.add(agent)
    workflow.actions.add(action)

    # A label with an owner is hidden from everyone else. The page gives a new
    # one to whoever makes it unless their settings say nobody.
    for model in (Tag, Correspondent, DocumentType, StoragePath):
        model.objects.update(owner=None)
    for person in User.objects.filter(is_active=True).exclude(pk=agent.pk):
        ui, _ = UiSettings.objects.get_or_create(user=person)
        ui.settings = ui.settings or {}
        ui.settings.setdefault("permissions", {})["default_owner"] = None
        ui.save()

    token, _ = Token.objects.get_or_create(user=agent)

print(f"token:{token.key}")
