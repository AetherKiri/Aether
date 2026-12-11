chapter main
{
    if (ExistSave(1))
    {
        Load(1);
    }
    CreateColor("background", 1, 0, 0, 320, 180, "BLUE");
    WaitKey();
    Delete("background");
    CreateColor("background", 1, 0, 0, 320, 180, "RED");
    Save(1);
    WaitKey();
    Delete("background");
    CreateColor("background", 1, 0, 0, 320, 180, "GREEN");
    WaitKey();
    Exit();
}
